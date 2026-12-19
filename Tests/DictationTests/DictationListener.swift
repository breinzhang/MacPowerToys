import Darwin
import Foundation
import Testing
import MacPowerToysCore

final class DictationListener: Sendable {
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

    func respond(_ body: String, status: Int = 200, delay: Duration = .zero) -> Task<String, Error> {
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
            try await Task.sleep(for: delay)
            let response = Data("HTTP/1.1 \(status) Response\r\nConnection: close\r\n\r\n\(body)".utf8)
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
