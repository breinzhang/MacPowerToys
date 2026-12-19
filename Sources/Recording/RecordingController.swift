import AppKit
import MacPowerToysCore
import Observation

@Observable @MainActor public final class RecordingController {
    public enum Phase: Equatable {
        case idle, starting, recording, saving, recover, ask, converting, completed, failed
    }

    public private(set) var phase = Phase.idle
    public private(set) var audio: URL?
    public private(set) var message = ""
    private(set) var duration = 0.0
    private(set) var level = 0.0
    private(set) var delivery: Delivery?
    private(set) var directory: DirectoryAccess?
    private var folder: URL?
    private var expected: Int?
    private var recorder: SegmentedAudioRecorder?
    private let lifecycle: LifecycleCoordinator
    private let pipeline: RecordingTranscriptionPipeline
    private let settings: @MainActor () -> AppSettingsDocument
    private var work: Task<Void, Never>?
    let openSettings: @MainActor () -> Void

    public init(lifecycle: LifecycleCoordinator, credentials: (any CredentialStoreProtocol)?,
                settings: @escaping @MainActor () -> AppSettingsDocument,
                openSettings: @escaping @MainActor () -> Void) {
        self.lifecycle = lifecycle
        self.settings = settings
        self.openSettings = openSettings
        pipeline = RecordingTranscriptionPipeline(lifecycle: lifecycle, credentials: credentials)
    }

    var clipboard: Bool { settings().recordingPreferences.outputMode == .clipboard }

    var destinations: String? {
        let document = settings()
        let names = [AIServiceRole.recordingASR, .recordingPolish].compactMap { role -> String? in
            guard let config = document.aiServices[role],
                  let profile = config.profiles.first(where: { $0.id == config.activeProfileID }),
                  profile.canActivate else { return nil }
            return "\(profile.baseURLString) · \(profile.modelID)"
        }
        return names.count == 2 ? "识别  \(names[0])\n润色  \(names[1])" : nil
    }

    public func discoverRecovery() async {
        guard phase == .idle else { return }
        let prefs = settings().recordingPreferences
        do {
            let (access, folders) = try await Task.detached {
                let access = try RecordingDirectoryManager.resolve(prefs, audio: true)
                return (access, try SegmentWriter.unfinished(in: access.url))
            }.value
            guard phase == .idle, let first = folders.first else { return }
            directory = access
            folder = first
            message = "发现 \(folders.count) 个未完成录音，可恢复已保存片段。"
            phase = .recover
        } catch {
            guard phase == .idle else { return }
            message = RecordingError.directory.rawValue
            phase = .failed
        }
    }

    public func toggle() async {
        if phase == .recording { await stop(); return }
        guard phase == .idle else { return }
        phase = .starting
        let capture = SegmentedAudioRecorder(lifecycle)
        recorder = capture
        capture.update = { [weak self, weak capture] seconds, peak in
            guard let self, recorder === capture, phase == .recording else { return }
            duration = seconds
            level = peak
        }
        capture.interrupt = { [weak self, weak capture] in
            guard let self, recorder === capture, phase == .recording else { return }
            Task { await self.stop(interrupted: true) }
        }
        do {
            try await capture.start(settings().recordingPreferences)
            directory = capture.directory
            folder = capture.folder
            phase = .recording
        } catch {
            _ = await capture.stop(interrupted: true)
            recorder = nil
            message = (error as? RecordingError)?.rawValue ?? RecordingError.interrupted.rawValue
            phase = .failed
        }
    }

    public func stop(interrupted: Bool = false) async {
        guard phase == .recording, let recorder else { return }
        phase = .saving
        let (frames, failure) = await recorder.stop(interrupted: interrupted)
        self.recorder = nil
        expected = frames
        if let failure {
            message = failure.rawValue + " 已封存可读片段，尾段可能丢失。"
            phase = frames > 0 ? .recover : .failed
            return
        }
        guard frames > 0 else { phase = .failed; message = "未录到音频。"; return }
        await saveRecording()
    }

    func saveRecording(elsewhere: Bool = false) async {
        guard let folder, let directory, phase == .recover || phase == .saving else { return }
        let recovering = phase == .recover
        guard let target = elsewhere ? RecordingDirectoryManager.choose() : directory.url else { return }
        phase = .saving
        do {
            let destination = try DirectoryAccess(target)
            let expected = expected
            let saved = try await Task.detached {
                try SegmentWriter.export(folder, to: target, expected: elsewhere ? nil : expected, salvage: elsewhere)
            }.value
            didSave(saved, in: destination, recovering: recovering)
            if elsewhere { message = "已另存可读部分，原片段已保留。" }
        } catch {
            message = RecordingError.audio.rawValue
            phase = .recover
        }
    }

    func didSave(_ saved: URL, in destination: DirectoryAccess, recovering: Bool) {
        audio = saved
        directory = destination
        folder = nil
        phase = recovering ? .completed : .ask
        message = "音频已保存"
    }

    public func dismiss() {
        if phase == .converting { work?.cancel(); return }
        guard ![.recording, .starting, .saving].contains(phase) else { return }
        audio = nil
        folder = nil
        directory = nil
        expected = nil
        delivery = nil
        duration = 0
        level = 0
        message = ""
        phase = .idle
    }

    public func convert() {
        guard phase == .ask, let audio else { return }
        guard destinations != nil else { openSettings(); return }
        phase = .converting
        message = "准备识别"
        let document = settings()
        work = Task {
            defer { work = nil }
            do {
                let result = try await pipeline.run(audio: audio, settings: document) { self.message = $0 }
                delivery = result
                switch result {
                case .file: message = "文字已保存"
                case .copied: message = "已复制到系统剪贴板"
                case .manual: message = "剪贴板已更新或写入失败，请手动复制。"
                case .unsaved: message = "文字保存失败，请重试或另存。"
                }
                phase = .completed
            } catch {
                phase = .ask
                message = (error as? RecognitionFailure)?.errorDescription
                    ?? (error as? AIServiceError)?.errorDescription ?? "转换已停止，音频已保留。"
            }
        }
    }

    func saveText(_ text: String, elsewhere: Bool) async {
        guard let audio, phase == .completed else { return }
        let prefs = settings().recordingPreferences
        let target = elsewhere ? RecordingDirectoryManager.choose() : nil
        if elsewhere && target == nil { return }
        phase = .saving
        defer { phase = .completed }
        do {
            let url = try await Task.detached {
                let access = try target.map(DirectoryAccess.init) ?? RecordingDirectoryManager.resolve(prefs, audio: false)
                defer { withExtendedLifetime(access) {} }
                return try RecordingDirectoryManager.save(text, name: audio.deletingPathExtension().lastPathComponent,
                                                          in: access.url)
            }.value
            delivery = .file(url)
            message = "文字已保存"
        } catch { message = RecordingError.directory.rawValue }
    }
}
