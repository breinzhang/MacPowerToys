import AppKit
import AVFoundation
import MacPowerToysCore

struct RecognitionFailure: LocalizedError {
    let index: Int
    var errorDescription: String? { "第 \(index) 片识别失败，录音已保留，请重试。" }
}

enum Delivery: Sendable, Equatable {
    case file(URL), copied, manual(String), unsaved(String)
}

actor RecordingTranscriptionPipeline {
    private var running = false
    private let lifecycle: LifecycleCoordinator
    private let credentials: (any CredentialStoreProtocol)?
    private let board: NSPasteboard.Name

    init(lifecycle: LifecycleCoordinator, credentials: (any CredentialStoreProtocol)?,
         board: NSPasteboard.Name = .general) {
        self.lifecycle = lifecycle
        self.credentials = credentials
        self.board = board
    }

    func run(audio: URL, settings: AppSettingsDocument,
             progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> Delivery {
        guard !running else { throw RecordingError.busy }
        running = true
        defer { running = false }
        let revision = await lifecycle.state.configRevisions[.recording, default: 0]
        guard let token = await lifecycle.beginOperation(module: .recording, configRevision: revision)
        else { throw RecordingError.inactive }
        let work = Task {
            try await validate(token)
            return try await convert(audio, settings, token, progress)
        }
        await lifecycle.registerInFlight(token: token) { work.cancel() }
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        await lifecycle.finishOperation(token: token)
        return try result.get()
    }

    private func validate(_ token: OperationToken) async throws {
        guard await lifecycle.validateCommit(token: token) else { throw CancellationError() }
    }

    private func convert(_ audio: URL, _ settings: AppSettingsDocument, _ token: OperationToken,
                         _ progress: @MainActor @Sendable (String) -> Void) async throws -> Delivery {
        let prefs = settings.recordingPreferences
        let count = prefs.outputMode == .clipboard ? await MainActor.run { NSPasteboard(name: board).changeCount } : nil
        func client(_ role: AIServiceRole) throws -> AIServiceClient {
            if let credentials { return try AIServiceClient(role: role, settings: settings, credentials: credentials) }
            guard let config = settings.aiServices[role],
                  let profile = config.profiles.first(where: { $0.id == config.activeProfileID }),
                  profile.canActivate, !profile.hasStoredCredential else { throw AIServiceError.notConfigured }
            return AIServiceClient(role: role, profile: profile)
        }
        let asr = try client(.recordingASR)
        let polish = try client(.recordingPolish)
        try RecordingDirectoryManager.inspect(audio, directory: false)
        let input = try AVAudioFile(forReading: audio, commonFormat: .pcmFormatInt16, interleaved: false)
        guard input.processingFormat == SegmentWriter.format, input.length > 0 else { throw RecordingError.audio }
        var transcript = ""
        var index = 0
        var overlap = Data()
        var read = 0
        while read < input.length {
            try await validate(token)
            let capacity = SegmentWriter.limit - overlap.count / 2
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: UInt32(capacity))
            else { throw RecordingError.audio }
            try input.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.int16ChannelData?[0] else { break }
            read += Int(buffer.frameLength)
            var pcm = overlap
            pcm.append(Data(bytes: channel, count: Int(buffer.frameLength) * 2))
            overlap = Data(pcm.suffix(16000))
            index += 1
            await progress("正在识别第 \(index) 片")
            try await validate(token)
            do {
                let text = try await asr.transcribe(wav: Self.wav(pcm), duration: Double(pcm.count) / 32000)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw AIServiceError.invalidResponse }
                let boundary = min(32, transcript.count, text.count)
                let duplicate = stride(from: boundary, through: 4, by: -1).first {
                    transcript.suffix($0) == text.prefix($0)
                } ?? 0
                if duplicate == 0 && !transcript.isEmpty { transcript += "\n" }
                transcript += text.dropFirst(duplicate)
            } catch {
                try await validate(token)
                throw RecognitionFailure(index: index)
            }
        }
        guard read > 0, abs(Int64(read) - input.length) <= 2048 else { throw RecordingError.audio }
        var paragraphs: [String] = []
        for line in transcript.components(separatedBy: "\n") {
            var tail = line[...]
            var paragraph = ""
            while !tail.isEmpty {
                let piece = String(tail.prefix(3000))
                tail = tail.dropFirst(piece.count)
                await progress("正在润色第 \(paragraphs.count + 1) 段")
                try await validate(token)
                let result = try? await polish.chat(system: "只润色标点和语病，保留数字、代码、术语和原意，仅返回正文。", user: piece)
                if let result, result.finishReason == "stop", Self.valid(piece, result.content) {
                    paragraph += result.content
                } else {
                    paragraph += piece
                }
            }
            paragraphs.append(paragraph)
        }
        let text = paragraphs.joined(separator: "\n")
        try await validate(token)
        if prefs.outputMode == .clipboard {
            return try await MainActor.run {
                try Task.checkCancellation()
                let pasteboard = NSPasteboard(name: board)
                guard pasteboard.changeCount == count else { return .manual(text) }
                pasteboard.clearContents()
                return pasteboard.setString(text, forType: .string) ? .copied : .manual(text)
            }
        }
        do {
            let access = try RecordingDirectoryManager.resolve(prefs, audio: false)
            defer { withExtendedLifetime(access) {} }
            try await validate(token)
            return .file(try RecordingDirectoryManager.save(text, name: audio.deletingPathExtension().lastPathComponent,
                                                           in: access.url))
        } catch {
            try await validate(token)
            return .unsaved(text)
        }
    }

    private static func valid(_ original: String, _ result: String) -> Bool {
        func tokens(_ text: String) -> [String] {
            text.matches(of: /\x60[^\x60]*\x60|[A-Za-z0-9_]+(?:[.\/+-][A-Za-z0-9_]+)*/).map { String($0.output) }
        }
        return result.count * 2 >= original.count && result.count <= original.count * 2 + 5
            && tokens(original) == tokens(result)
    }

    private static func wav(_ pcm: Data) -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ number: T) {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(pcm.count + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(16000))
        append(UInt32(32000))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
