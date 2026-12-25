import AVFoundation
import MacPowerToysCore
import Synchronization

private typealias Directory = RecordingDirectoryManager

final class SegmentWriter {
    private static let prefix = ".MacPowerToys-"
    static let limit = 960_000
    static var format: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
    }
    let folder: URL
    private var file: AVAudioFile?
    private(set) var frames = 0
    private var closed = false

    init(directory: URL) throws {
        try Directory.check(directory, reserve: 4_000_000)
        folder = directory.appending(path: "\(Self.prefix)\(UUID())", directoryHint: .isDirectory)
        guard mkdir(folder.path, 0o700) == 0 else { throw RecordingError.directory }
    }

    func append(_ samples: UnsafeBufferPointer<Int16>) throws {
        guard !closed else { throw RecordingError.interrupted }
        var offset = 0
        while offset < samples.count {
            let position = frames % Self.limit
            if position == 0 || position / 16000 != (position + samples.count - offset) / 16000 {
                try Directory.check(folder, reserve: 4_000_000)
            }
            if file == nil {
                let url = folder.appending(path: Self.filename(folder, frames / Self.limit))
                let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
                guard fd >= 0 else { throw RecordingError.directory }
                close(fd)
                file = try AVAudioFile(forWriting: url, settings: Self.format.settings,
                                       commonFormat: .pcmFormatInt16, interleaved: false)
            }
            let n = min(Self.limit - position, samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: UInt32(n)),
                  let channel = buffer.int16ChannelData?[0], let source = samples.baseAddress,
                  let file else { throw RecordingError.audio }
            buffer.frameLength = UInt32(n)
            channel.update(from: source + offset, count: n)
            try file.write(from: buffer)
            frames += n
            offset += n
            if frames % Self.limit == 0 { file.close(); self.file = nil }
        }
    }

    func seal() {
        closed = true
        file?.close()
        file = nil
        if frames == 0 { rmdir(folder.path) }
    }

    private static func filename(_ folder: URL, _ index: Int) -> String {
        "\(folder.lastPathComponent.dropFirst(prefix.count))-\(index).caf"
    }

    private static func validate(_ folder: URL) throws -> stat {
        let info = try Directory.inspect(folder, directory: true)
        guard folder.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(folder.lastPathComponent.dropFirst(prefix.count))) != nil,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw RecordingError.directory }
        return info
    }

    private static func fragments(_ folder: URL) throws -> [Int] {
        let id = folder.lastPathComponent.dropFirst(prefix.count)
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name -> Int? in
            guard name.hasPrefix("\(id)-"), name.hasSuffix(".caf"),
                  let index = Int(name.dropFirst(id.count + 1).dropLast(4)), index >= 0,
                  name == filename(folder, index) else { return nil }
            return index
        }.sorted()
    }

    static func unfinished(in directory: URL) throws -> [URL] {
        try Directory.inspect(directory, directory: true)
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { (try? validate($0)) != nil && (try? fragments($0).isEmpty) == false }
    }

    static func export(_ folder: URL, to directory: URL, expected: Int? = nil, salvage: Bool = false) throws -> URL {
        let info = try validate(folder)
        try Directory.check(directory)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "录音 " + formatter.string(from: Date(timeIntervalSince1970: Double(info.st_birthtimespec.tv_sec)))
        let work = directory.appending(path: ".encoding-\(UUID())")
        guard mkdir(work.path, 0o700) == 0 else { throw RecordingError.directory }
        let temp = work.appending(path: "audio.m4a")
        defer { unlink(temp.path); rmdir(work.path) }
        let output = try AVAudioFile(forWriting: temp, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000
        ])
        let entries = try fragments(folder)
        var total: Int64 = 0
        var parts: [(URL, ino_t)] = []
        for (position, index) in entries.enumerated() {
            guard salvage || position == index else { throw RecordingError.audio }
            let url = folder.appending(path: filename(folder, index))
            let buffer: AVAudioPCMBuffer
            let inode: ino_t
            do {
                let part = try Directory.inspect(url, directory: false)
                guard part.st_uid == geteuid() else { throw RecordingError.audio }
                inode = part.st_ino
                let input = try AVAudioFile(forReading: url)
                guard input.fileFormat.commonFormat == .pcmFormatInt16, input.processingFormat == output.processingFormat, input.length > 0, input.length <= limit,
                      salvage || index == entries.count - 1 || input.length == limit,
                      let decoded = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: UInt32(input.length))
                else { throw RecordingError.audio }
                buffer = decoded
                try input.read(into: buffer)
                guard buffer.frameLength == input.length else { throw RecordingError.audio }
            } catch {
                if salvage { continue }
                throw error
            }
            try output.write(from: buffer)
            total += Int64(buffer.frameLength)
            parts.append((url, inode))
        }
        output.close()
        guard total > 0, expected.map({ total == $0 }) ?? true else { throw RecordingError.audio }
        let check = try AVAudioFile(forReading: temp)
        guard abs(check.length - total) <= 2048, check.processingFormat.sampleRate == 16000,
              let probe = AVAudioPCMBuffer(pcmFormat: check.processingFormat, frameCapacity: 4096)
        else { throw RecordingError.audio }
        var decoded: Int64 = 0
        while decoded < check.length {
            try check.read(into: probe)
            if probe.frameLength == 0 { break }
            decoded += Int64(probe.frameLength)
        }
        guard abs(decoded - total) <= 2048 else { throw RecordingError.audio }
        guard chmod(temp.path, 0o600) == 0 else { throw RecordingError.directory }
        let result = try Directory.commit(temp, in: directory, name: name, ext: "m4a")
        if !salvage, let current = try? validate(folder), current.st_ino == info.st_ino, current.st_dev == info.st_dev {
            for (url, inode) in parts where (try? Directory.inspect(url, directory: false).st_ino) == inode {
                unlink(url.path)
            }
            rmdir(folder.path)
        }
        return result
    }
}

private final class InputFlag: Sendable { let value = Atomic(false) }

final class CaptureSink: Sendable {
    private struct State: @unchecked Sendable {
        var writer: SegmentWriter?
        var converter: AVAudioConverter?
        var stopped = false
        var failure: RecordingError?
    }
    private let state = Mutex(State())

    func prepare(_ directory: URL) throws -> URL {
        try state.withLock {
            guard !$0.stopped else { throw RecordingError.inactive }
            let writer = try SegmentWriter(directory: directory)
            $0.writer = writer
            return writer.folder
        }
    }

    func consume(_ input: AVAudioPCMBuffer) -> (Double, Double)? {
        state.withLock { state in
            guard !state.stopped, let writer = state.writer else { return nil }
            do {
                if state.converter == nil {
                    state.converter = AVAudioConverter(from: input.format, to: SegmentWriter.format)
                }
                let capacity = ceil(Double(input.frameLength) * 16000 / input.format.sampleRate) + 64
                guard let converter = state.converter,
                      let output = AVAudioPCMBuffer(pcmFormat: SegmentWriter.format, frameCapacity: UInt32(capacity))
                else { throw RecordingError.audio }
                let supplied = InputFlag()
                nonisolated(unsafe) let source = input
                let status = converter.convert(to: output, error: nil) { _, status in
                    if supplied.value.exchange(true, ordering: .relaxed) {
                        status.pointee = .noDataNow
                        return nil
                    }
                    status.pointee = .haveData
                    return source
                }
                guard status != .error, let channel = output.int16ChannelData?[0] else { throw RecordingError.audio }
                let samples = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
                try writer.append(samples)
                let peak = samples.reduce(0) { max($0, abs(Int($1))) }
                return (Double(writer.frames) / 16000, Double(peak) / 32768)
            } catch {
                state.failure = error as? RecordingError ?? .interrupted
                state.stopped = true
                writer.seal()
                return nil
            }
        }
    }

    @discardableResult func seal(interrupted: Bool) -> (Int, RecordingError?) {
        state.withLock {
            if interrupted && !$0.stopped { $0.failure = .interrupted }
            $0.stopped = true
            $0.writer?.seal()
            return ($0.writer?.frames ?? 0, $0.failure)
        }
    }
}

@MainActor final class SegmentedAudioRecorder {
    private let lifecycle: LifecycleCoordinator
    let sink = CaptureSink()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var lease: MicrophoneLease?
    private var token: OperationToken?
    private(set) var directory: DirectoryAccess?
    private(set) var folder: URL?
    var update: (Double, Double) -> Void = { _, _ in }
    var interrupt: () -> Void = {}

    init(_ lifecycle: LifecycleCoordinator) { self.lifecycle = lifecycle }

    func acquire() async throws {
        let revision = await lifecycle.state.configRevisions[.recording, default: 0]
        guard let token = await lifecycle.beginOperation(module: .recording, configRevision: revision)
        else { throw RecordingError.inactive }
        self.token = token
        let result = await lifecycle.microphone.acquire(owner: .recording, generation: token.generation) {
            [weak self, sink] _ in
            sink.seal(interrupted: true)
            Task { @MainActor in self?.interrupt() }
        }
        guard case .success(let lease) = result else {
            await lifecycle.finishOperation(token: token)
            throw RecordingError.busy
        }
        self.lease = lease
        guard await lifecycle.validateCommit(token: token) else { throw RecordingError.inactive }
    }

    func start(_ settings: RecordingPreferencesRecord) async throws {
        try await acquire()
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecordingError.permission }
        let access = try await Task.detached { try Directory.resolve(settings, audio: true) }.value
        directory = access
        guard let token, await lifecycle.validateCommit(token: token) else { throw RecordingError.inactive }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw RecordingError.interrupted }
        folder = try sink.prepare(access.url)
        self.engine = engine
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: nil) { @Sendable [weak self, sink] _ in
            sink.seal(interrupted: true)
            Task { @MainActor in self?.interrupt() }
        }
        node.installTap(onBus: 0, bufferSize: 2048, format: format, block: audioTap)
        try engine.start()
    }

    var audioTap: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { @Sendable [weak self, sink] input, _ in
            let meter = sink.consume(input)
            Task { @MainActor in
                guard let meter, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                    self?.interrupt()
                    return
                }
                self?.update(meter.0, meter.1)
            }
        }
    }

    func stop(interrupted: Bool) async -> (Int, RecordingError?) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        let result = sink.seal(interrupted: interrupted)
        if let lease { await lifecycle.microphone.release(lease) }
        if let token { await lifecycle.finishOperation(token: token) }
        return result
    }
}
