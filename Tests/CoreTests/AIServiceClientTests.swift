import Darwin
import Foundation
import Testing
import MacPowerToysCore

private final class Loopback: Sendable {
    let socketFD: Int32
    let url: String

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 2) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard ready else { close(fd); throw POSIXError(.EADDRNOTAVAIL) }
        socketFD = fd
        url = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/v1"
    }

    deinit { close(socketFD) }

    func pending(_ milliseconds: Int32) -> Bool {
        var item = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
        return poll(&item, 1, milliseconds) > 0
    }

    func respond(_ body: String, status: Int = 200, headers: String = "") -> Task<String, Error> {
        Task.detached {
            guard self.pending(5000) else { throw POSIXError(.ETIMEDOUT) }
            let fd = accept(self.socketFD, nil, nil)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            defer { close(fd) }
            var flag: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, 4)
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var request = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                guard count > 0 else { throw POSIXError(.EIO) }
                request.append(contentsOf: buffer.prefix(count))
                guard let split = request.range(of: Data("\r\n\r\n".utf8)) else { continue }
                let header = String(decoding: request[..<split.lowerBound], as: UTF8.self).lowercased()
                let line = header.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
                let length = line.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if request.count >= split.upperBound + length { break }
            }
            let response = Data("HTTP/1.1 \(status) Response\r\nConnection: close\r\n\(headers)\r\n\(body)".utf8)
            response.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let n = send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                    if n <= 0 { break }
                    offset += n
                }
            }
            return String(decoding: request, as: UTF8.self)
        }
    }

    func client(_ role: AIServiceRole = .translate, key: String? = nil) -> AIServiceClient {
        AIServiceClient(role: role, profile: .init(name: "test", baseURLString: url, modelID: "model"), apiKey: key)
    }
}

@Test func modelsWithoutAuthorization() async throws {
    let listener = try Loopback()
    for key in [nil, "  \n"] {
        let exchange = listener.respond(#"{"data":[{"id":"model"}]}"#)
        let models = try await listener.client(key: key).models()
        let request = try await exchange.value
        #expect(models == ["model"])
        #expect(request.hasPrefix("GET /v1/models "))
        #expect(!request.lowercased().contains("authorization:"))
    }
}

@Test func chatContract() async throws {
    let listener = try Loopback()
    let exchange = listener.respond(#"{"choices":[{"message":{"content":"你好","reasoning_content":"ignore"},"finish_reason":"length"}]}"#)
    let result = try await listener.client().chat(system: "translate", user: "hello")
    #expect(result.content == "你好")
    #expect(result.finishReason == "length")
    let request = try await exchange.value
    #expect(request.hasPrefix("POST /v1/chat/completions "))
    let body = try #require(request.components(separatedBy: "\r\n\r\n").last)
    let json = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    #expect(Set(json.keys) == ["messages", "model", "stream"])
    #expect(json["stream"] as? Bool == false)
    #expect(json["model"] as? String == "model")
    #expect(json["messages"] as? [[String: String]] == [["role":"system","content":"translate"],["role":"user","content":"hello"]])
}

@Test(arguments: [true, false]) func transcriptionContract(stream: Bool) async throws {
    let listener = try Loopback()
    let events = """
    event: transcript.text.delta
    data: {"delta":"draft"}

    data: {"type":"transcript.text.done","text":"final"}

    """
    let exchange = listener.respond(stream ? events : #"{"text":"final"}"#)
    let value = try await listener.client(stream ? .dictationASR : .recordingASR)
        .transcribe(wav: Data("RIFFsampleWAVE".utf8), duration: 1, stream: stream)
    #expect(value == "final")
    let request = try await exchange.value
    #expect(request.hasPrefix("POST /v1/audio/transcriptions "))
    #expect(request.contains("multipart/form-data; boundary="))
    #expect(request.contains("name=\"file\"; filename=\"audio.wav\""))
    #expect(request.contains("RIFFsampleWAVE"))
    #expect(request.contains("name=\"model\"\r\n\r\nmodel"))
    #expect(request.contains("name=\"stream\"\r\n\r\ntrue") == stream)
    #expect(request.components(separatedBy: "Content-Disposition:").count == (stream ? 4 : 3))
}

@Test(arguments: [301, 302, 303, 307, 308]) func redirectStopsAtOrigin(code: Int) async throws {
    let origin = try Loopback()
    let target = try Loopback()
    let exchange = origin.respond("", status: code, headers: "Location: \(target.url)/models\r\n")
    await #expect(throws: AIServiceError.redirect) { try await origin.client(key: "sample").models() }
    let authorized = try await exchange.value.contains("Authorization: Bearer sample")
    #expect(authorized)
    #expect(!target.pending(50))
}

@Test func responseFailures() async throws {
    let server = try Loopback()
    let cases: [(Int, AIServiceError)] = [(401,.authentication), (403,.authentication), (404,.notFound),
                                          (429,.rateLimited), (500,.server), (200,.invalidResponse), (200,.tooLarge)]
    for (code, error) in cases {
        let exchange = server.respond(error == .tooLarge ? String(repeating: "a", count: 2097153) : "{", status: code)
        await #expect(throws: error) { try await server.client().models() }
        _ = try await exchange.value
    }
}

@Test func invalidTargets() async throws {
    for url in ["http://localhost", "http://127.0.0.2", "http://127.0.0.1/%252e%252e", "https://example.org/v1/models"] {
        let client = AIServiceClient(role: .translate, profile: .init(name: "x", baseURLString: url, modelID: "x"))
        await #expect(throws: AIServiceError.invalidEndpoint) { try await client.models() }
    }
    let client = AIServiceClient(role: .translate, profile: .init(name: "x", baseURLString: "https://example.org", modelID: "x"), apiKey: "  ")
    await #expect(throws: AIServiceError.credentialUnavailable) { try await client.models() }
}

@Test func chatRejectsInvalidTextBeforeConnecting() async throws {
    let server = try Loopback()
    let client = server.client()
    await #expect(throws: AIServiceError.emptyInput) {
        try await client.chat(system: "translate", user: " \n\t")
    }
    await #expect(throws: AIServiceError.inputTooLong) {
        try await client.chat(system: "translate", user: String(repeating: "文", count: 8001))
    }
    #expect(!server.pending(0))
}
