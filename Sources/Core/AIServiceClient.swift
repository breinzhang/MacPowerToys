import Foundation

public enum AIServiceError: String, LocalizedError, Sendable {
    case notConfigured = "请先选择有效配置和模型"
    case emptyInput = "文本为空"
    case inputTooLong = "文本超过 8,000 字符，请缩短后重试"
    case invalidEndpoint = "请检查 Base URL"
    case credentialUnavailable = "密钥不可用，请重新输入"
    case authentication = "鉴权失败，请检查密钥"
    case notFound = "端点或模型不存在"
    case rateLimited = "请求过于频繁，请稍后重试"
    case server = "服务端错误"
    case timeout = "请求超时"
    case redirect = "已阻止重定向"
    case tooLarge = "响应超过 2 MiB"
    case invalidResponse = "响应格式无效"
    case transport = "连接失败"
    case rejected = "服务拒绝请求"

    public var errorDescription: String? { rawValue }
}

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

public struct AIServiceClient: Sendable {
    public struct Completion: Sendable {
        public let content: String
        public let finishReason: String?
    }

    private enum Endpoint: String {
        case models, chat = "chat/completions", audio = "audio/transcriptions"
    }

    private let role: AIServiceRole
    private let profile: AIServiceProfile
    private let key: String

    public init(role: AIServiceRole, profile: AIServiceProfile, apiKey: String? = nil) {
        self.role = role
        self.profile = profile
        key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public init(role: AIServiceRole, settings: AppSettingsDocument,
                credentials: any CredentialStoreProtocol) throws {
        guard let config = settings.aiServices[role],
              let profile = config.profiles.first(where: { $0.id == config.activeProfileID }),
              profile.canActivate else { throw AIServiceError.notConfigured }
        guard profile.hasStoredCredential else {
            self.init(role: role, profile: profile)
            return
        }
        guard let data = try? credentials.read(role: role, profileID: profile.id, version: profile.credentialVersion),
              let value = String(data: data, encoding: .utf8),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AIServiceError.credentialUnavailable }
        self.init(role: role, profile: profile, apiKey: value)
    }

    public func models() async throws -> [String] {
        struct List: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        let data = try await send(.models, timeout: 10)
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw AIServiceError.invalidResponse }
        var seen = Set<String>()
        return list.data.map(\.id).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func chat(system: String, user: String) async throws -> Completion {
        guard role == .translate || role == .dictationPolish || role == .recordingPolish else {
            throw AIServiceError.notConfigured
        }
        guard !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIServiceError.emptyInput }
        guard role != .translate || user.count <= 8000 else { throw AIServiceError.inputTooLong }
        let body = try JSONSerialization.data(withJSONObject: [
            "model": profile.modelID, "stream": false,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]]
        ])
        let data = try await send(.chat, timeout: role == .translate ? 45 : 30, body: body)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["choices"] as? [Any])?.first as? [String: Any],
              let message = first["message"] as? [String: Any], let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AIServiceError.invalidResponse }
        return Completion(content: content, finishReason: first["finish_reason"] as? String)
    }

    public func transcribe(wav: Data, duration: TimeInterval, stream: Bool = false) async throws -> String {
        guard role == .dictationASR || role == .recordingASR, duration >= 0, (duration * 2).isFinite,
              !profile.modelID.contains(where: { $0.isNewline }) else { throw AIServiceError.notConfigured }
        let boundary = UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        field("model", profile.modelID)
        if stream { field("stream", "true") }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        body.append(wav)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        let data = try await send(.audio, timeout: role == .dictationASR ? 5 : max(30, duration * 2),
                                  body: body, type: "multipart/form-data; boundary=\(boundary)")
        return try transcript(data)
    }

    private func transcript(_ data: Data) throws -> String {
        struct Event: Decodable { let type, text, delta: String? }
        let decoder = JSONDecoder()
        if let text = (try? decoder.decode(Event.self, from: data))?.text { return text }
        guard let source = String(data: data, encoding: .utf8) else { throw AIServiceError.invalidResponse }
        var deltas = ""
        for block in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
            let payload = lines.filter { $0.hasPrefix("data:") }.map { $0.dropFirst(5) }.joined(separator: "\n")
            if payload.isEmpty || payload.trimmingCharacters(in: .whitespaces) == "[DONE]" { continue }
            guard let event = try? decoder.decode(Event.self, from: Data(payload.utf8)) else {
                throw AIServiceError.invalidResponse
            }
            let name = lines.first { $0.hasPrefix("event:") }?.dropFirst(6).trimmingCharacters(in: .whitespaces)
            switch event.type ?? name {
            case "transcript.text.delta": deltas += event.delta ?? ""
            case "transcript.text.done":
                if let text = event.text { return text }
                guard !deltas.isEmpty else { throw AIServiceError.invalidResponse }
                return deltas
            default: continue
            }
        }
        throw AIServiceError.invalidResponse
    }

    private func send(_ endpoint: Endpoint, timeout: TimeInterval, body: Data? = nil,
                      type: String = "application/json") async throws -> Data {
        try Task.checkCancellation()
        guard let base = try? EndpointURLValidator.validate(profile.baseURLString) else {
            throw AIServiceError.invalidEndpoint
        }
        let local = EndpointURLValidator.isLoopback(base)
        guard (!key.isEmpty || (local && !profile.hasStoredCredential)),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AIServiceError.credentialUnavailable }
        guard endpoint == .models || !profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AIServiceError.notConfigured }

        // The root validator deliberately rejects endpoint suffixes. Validate the final URL minus the exact suffix.
        let suffix = "/" + endpoint.rawValue
        let url = base.appending(path: endpoint.rawValue, directoryHint: .notDirectory)
        guard url.absoluteString.hasSuffix(suffix),
              let root = try? EndpointURLValidator.validate(String(url.absoluteString.dropLast(suffix.count))),
              root.host == base.host, root.scheme == base.scheme, root.port == base.port,
              EndpointURLValidator.isLoopback(url) == local else { throw AIServiceError.invalidEndpoint }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        if local { config.connectionProxyDictionary = [:] }
        let session = URLSession(configuration: config, delegate: RedirectBlocker(), delegateQueue: nil)
        // A connected model may need the full resource deadline before producing its first byte.
        let connectionLimit = Task {
            try await Task.sleep(for: .seconds(10))
            for task in await session.allTasks where task.countOfBytesSent == 0 && task.response == nil {
                task.cancel()
            }
        }
        defer {
            connectionLimit.cancel()
            session.invalidateAndCancel()
        }
        var request = URLRequest(url: url)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue(type, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw AIServiceError.invalidResponse }
            switch http.statusCode {
            case 200..<300: break
            case 300..<400: throw AIServiceError.redirect
            case 401, 403: throw AIServiceError.authentication
            case 404: throw AIServiceError.notFound
            case 429: throw AIServiceError.rateLimited
            case 500..<600: throw AIServiceError.server
            default: throw AIServiceError.rejected
            }
            let limit = 2 * 1024 * 1024
            guard response.expectedContentLength <= limit else { throw AIServiceError.tooLarge }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw AIServiceError.tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } catch let error as AIServiceError { throw error }
        catch {
            try Task.checkCancellation()
            if let urlError = error as? URLError, [.timedOut, .cancelled].contains(urlError.code) {
                throw AIServiceError.timeout
            }
            throw AIServiceError.transport
        }
    }
}
