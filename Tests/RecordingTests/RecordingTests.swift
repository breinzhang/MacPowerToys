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

}

import AVFoundation
@testable import MacPowerToysRecording

private func temporary() throws -> URL {
    let path = try #require(realpath(URL.temporaryDirectory.path, nil))
    defer { free(path) }
    let url = URL(filePath: String(cString: path)).appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func record(_ directory: URL, seconds: Int) throws -> URL {
    let writer = try SegmentWriter(directory: directory)
    let samples = (0..<16000).map { Int16(8000 * sin(Double($0) * 0.1)) }
    for _ in 0..<seconds { try samples.withUnsafeBufferPointer { try writer.append($0) } }
    writer.seal()
    return writer.folder
}

@Test func longRecording() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = try record(directory, seconds: 185)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4)
    #expect(try SegmentWriter.unfinished(in: directory).count == 1)
    #expect(throws: RecordingError.self) { try SegmentWriter.export(folder, to: directory, expected: 1) }
    let audio = try SegmentWriter.export(folder, to: directory, expected: 185 * 16000)
    let file = try AVAudioFile(forReading: audio)
    #expect(abs(file.length - 185 * 16000) <= 2048)
    #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
    #expect(try SegmentWriter.unfinished(in: directory).isEmpty)
    let duplicate = directory.appending(path: "duplicate.m4a")
    try FileManager.default.copyItem(at: audio, to: duplicate)
    let second = try RecordingDirectoryManager.commit(duplicate, in: directory,
        name: audio.deletingPathExtension().lastPathComponent, ext: "m4a")
    #expect(second.lastPathComponent.hasSuffix(" (2).m4a"))
    #expect(FileManager.default.fileExists(atPath: audio.path))
}

import AppKit

@Test func pathsAndPermissions() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let link = directory.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
    #expect(throws: RecordingError.self) { try SegmentWriter(directory: link) }
    #expect(throws: RecordingError.space) { try RecordingDirectoryManager.check(directory, reserve: .max) }
    var prefs = RecordingPreferencesRecord()
    prefs.audioDirectoryBookmarkBase64 = "broken"
    #expect(throws: RecordingError.directory) { try RecordingDirectoryManager.resolve(prefs, audio: true) }
    let folder = try record(directory, seconds: 2)
    let piece = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
    let other = directory.appending(path: "other.caf")
    try FileManager.default.moveItem(at: piece, to: other)
    try FileManager.default.createSymbolicLink(at: piece, withDestinationURL: other)
    #expect(throws: RecordingError.self) { try SegmentWriter.export(folder, to: directory) }
    #expect(FileManager.default.fileExists(atPath: other.path))
}

private func configured(_ directory: URL, _ server: Loopback) async throws -> AppSettingsDocument {
    let store = SettingsStore(directory: directory.appending(path: "settings"))
    _ = await store.load()
    var settings = AppSettingsDocument()
    for role in [AIServiceRole.recordingASR, .recordingPolish] {
        let profile = AIServiceProfile(name: "local", baseURLString: server.url, modelID: role.rawValue)
        try await store.upsertProfile(profile, role: role)
        settings = try await store.selectActiveProfile(role: role, profileID: profile.id)
    }
    settings.recordingPreferences.textDirectoryBookmarkBase64 = try RecordingDirectoryManager.bookmark(directory)
    settings.recordingPreferences.textDirectoryDisplayPath = directory.path
    return settings
}

@Test @MainActor func uploadAndDelivery() async throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = try Loopback()
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let pipeline = RecordingTranscriptionPipeline(lifecycle: lifecycle, credentials: nil, board: board.name)
    var settings = try await configured(directory, server)
    let audio = try SegmentWriter.export(record(directory, seconds: 65), to: directory)
    let original = try Data(contentsOf: audio)
    let first = audio.deletingPathExtension().appendingPathExtension("txt")
    try Data("已有内容".utf8).write(to: first)
    let service = Task.detached {
        for reply in [#"{"text":"编号42共同部分"}"#, #"{"text":"共同部分结束"}"#,
                      #"{"choices":[{"finish_reason":"stop","message":{"content":"编号99共同部分结束"}}]}"#] {
            let request = try await server.respond(reply).value
            if reply.contains("choices") {
                #expect(request.contains("recording.polish"))
                #expect(request.contains("编号42共同部分结束"))
            } else {
                #expect(request.contains("recording.asr"))
                #expect(request.contains("RIFF") && request.contains("WAVEfmt "))
            }
        }
    }
    let result = try await pipeline.run(audio: audio, settings: settings) { _ in }
    try await service.value
    guard case .file(let url) = result else { Issue.record("未生成文本"); return }
    #expect(url.lastPathComponent.hasSuffix(" (2).txt"))
    #expect(try String(contentsOf: url, encoding: .utf8) == "编号42共同部分结束")
    #expect(try String(contentsOf: first, encoding: .utf8) == "已有内容")
    let failure = Task.detached {
        _ = try await server.respond(#"{"text":"第一片"}"#).value
        _ = try await server.respond("{}", status: 500).value
    }
    do {
        _ = try await pipeline.run(audio: audio, settings: settings) { _ in }
        Issue.record("识别失败时生成了结果")
    } catch let error as RecognitionFailure { #expect(error.index == 2) }
    try await failure.value
    #expect(try Data(contentsOf: audio) == original)
    settings.recordingPreferences.outputMode = .clipboard
    let short = try SegmentWriter.export(record(directory, seconds: 2), to: directory)
    for conflict in [true, false] {
        let responses = Task.detached {
            _ = try await server.respond(#"{"text":"内容42"}"#).value
            _ = try await server.respond("{}", status: 500).value
        }
        let output = try await pipeline.run(audio: short, settings: settings) { _ in
            if conflict {
                board.clearContents()
                board.setString("外部内容", forType: .string)
            }
        }
        try await responses.value
        #expect(output == (conflict ? .manual("内容42") : .copied))
        #expect(board.string(forType: .string) == (conflict ? "外部内容" : "内容42"))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".txt") }.count == 2)
}

@Test @MainActor func microphoneAndRecovery() async throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let dictation = try await lifecycle.microphone.acquire(owner: .dictation, generation: 0) { _ in }.get()
    let recorder = SegmentedAudioRecorder(lifecycle)
    await #expect(throws: RecordingError.busy) { try await recorder.acquire() }
    #expect(await lifecycle.microphone.currentLease == dictation)
    await lifecycle.microphone.release(dictation)
    try await recorder.acquire()
    let folder = try recorder.sink.prepare(directory)
    let tap = recorder.audioTap
    try await Task.detached {
        #expect(pthread_main_np() == 0)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        input.frameLength = 4800
        for channel in 0..<2 {
            for i in 0..<4800 { input.floatChannelData?[channel][i] = sin(Float(i) * 0.1) }
        }
        for index in 0..<20 {
            tap(input, AVAudioTime(sampleTime: Int64(index * 4800), atRate: format.sampleRate))
        }
    }.value
    await lifecycle.enterSuspension(.sleep)
    #expect(await lifecycle.microphone.currentLease == nil)
    let late = try #require(AVAudioPCMBuffer(pcmFormat: SegmentWriter.format, frameCapacity: 1))
    #expect(recorder.sink.consume(late) == nil)
    let (frames, error) = await recorder.stop(interrupted: true)
    #expect(error == .interrupted)
    #expect(frames > 31000)
    let audio = try SegmentWriter.export(folder, to: directory, expected: frames)
    #expect(try AVAudioFile(forReading: audio).length > 31000)
}

@Test(arguments: [true, false]) @MainActor func onlySaveAndSuspendConversion(sleep: Bool) async throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = try Loopback()
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let settings = try await configured(directory, server)
    let controller = RecordingController(lifecycle: lifecycle, credentials: nil, settings: { settings }, openSettings: {})
    let audio = try SegmentWriter.export(record(directory, seconds: 63), to: directory)
    controller.didSave(audio, in: try DirectoryAccess(directory), recovering: false)
    #expect(controller.phase == .ask)
    controller.dismiss()
    #expect(!server.pending(50))
    controller.didSave(audio, in: try DirectoryAccess(directory), recovering: false)
    controller.convert()
    controller.convert()
    let connected = await Task.detached { server.pending(3000) }.value
    #expect(connected)
    if sleep { await lifecycle.enterSuspension(.sleep) } else { await lifecycle.bumpConfigRevision(for: .recording) }
    _ = try? await server.respond(#"{"text":"过期"}"#).value
    for _ in 0..<100 where controller.phase == .converting { try await Task.sleep(for: .milliseconds(10)) }
    #expect(controller.phase == .ask)
    #expect(controller.audio == audio)
    #expect(!server.pending(50))
    #expect(FileManager.default.fileExists(atPath: audio.path))
}

@Test func recognitionTimeout() async throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = try Loopback()
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let settings = try await configured(directory, server)
    let audio = try SegmentWriter.export(record(directory, seconds: 2), to: directory)
    let original = try Data(contentsOf: audio)
    let pipeline = RecordingTranscriptionPipeline(lifecycle: lifecycle, credentials: nil)
    let response = server.respond("{}", delay: .seconds(40))
    defer { response.cancel() }
    let start = ContinuousClock.now
    do {
        _ = try await pipeline.run(audio: audio, settings: settings) { _ in }
        Issue.record("超时后生成了结果")
    } catch let error as RecognitionFailure { #expect(error.index == 1) }
    let elapsed = start.duration(to: .now)
    #expect(elapsed >= .seconds(29) && elapsed < .seconds(40))
    #expect(try Data(contentsOf: audio) == original)
    #expect(!server.pending(50))
    #expect(!FileManager.default.fileExists(atPath: audio.deletingPathExtension().appendingPathExtension("txt").path))
}

@Test func writeFailureAndRecoveryIsolation() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let writer = try SegmentWriter(directory: directory)
    let samples = [Int16](repeating: 100, count: 16000)
    for _ in 0..<60 { try samples.withUnsafeBufferPointer { try writer.append($0) } }
    #expect(chmod(writer.folder.path, 0o500) == 0)
    #expect(throws: RecordingError.directory) {
        try samples.withUnsafeBufferPointer { try writer.append($0) }
    }
    writer.seal()
    #expect(chmod(writer.folder.path, 0o700) == 0)
    let alien = writer.folder.appending(path: "other.caf")
    try Data("保留".utf8).write(to: alien)
    let saved = try SegmentWriter.export(writer.folder, to: directory, expected: writer.frames)
    #expect(try AVAudioFile(forReading: saved).length >= 959000)
    #expect(try String(contentsOf: alien, encoding: .utf8) == "保留")
    #expect(try SegmentWriter.unfinished(in: directory).isEmpty)
}
