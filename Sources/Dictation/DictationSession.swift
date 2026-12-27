import AppKit
import AVFoundation
import MacPowerToysCore

public enum DictationError: Error {
    case device, permission, unavailable, target, conflict(MicrophoneConflictError), manual(String)
}

@MainActor public final class DictationSession {
    private let lifecycle: LifecycleCoordinator
    private let target: any TextInsertionTargetProtocol
    private let asr: AIServiceClient
    private let polish: AIServiceClient?
    private let revision: UInt64
    private var range: InputRangeStateMachine
    private var token: OperationToken?
    private var lease: MicrophoneLease?
    private var capture: MicrophoneCapture?
    private var capsule: DictationCapsule?
    private var recognition: RollingRecognition?
    private var request: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var observing = false
    private var started = false
    private var released = false
    public private(set) var finished = false
    public var onFinish: ((DictationError?) -> Void)?

    public convenience init(lifecycle: LifecycleCoordinator, target: any TextInsertionTargetProtocol,
                            settings: AppSettingsDocument, credentials: any CredentialStoreProtocol,
                            configRevision: UInt64, polish: Bool) throws {
        try self.init(lifecycle: lifecycle, target: target, revision: configRevision,
                      asr: AIServiceClient(role: .dictationASR, settings: settings, credentials: credentials),
                      polish: polish ? AIServiceClient(role: .dictationPolish, settings: settings, credentials: credentials) : nil)
    }

    init(lifecycle: LifecycleCoordinator, target: any TextInsertionTargetProtocol, revision: UInt64,
         asr: AIServiceClient, polish: AIServiceClient?) throws {
        guard let state = InputRangeStateMachine(try target.snapshot(controlledRange: nil)) else {
            throw DictationError.target
        }
        range = state
        self.lifecycle = lifecycle
        self.target = target
        self.revision = revision
        self.asr = asr
        self.polish = polish
    }

    isolated deinit {
        if !finished {
            onFinish = nil
            finish(nil)
        }
    }

    public func keyDown(screen: NSScreen) async {
        guard !started, !finished else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            finish(.permission)
            if Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            return
        case .authorized: break
        default: finish(.permission); return
        }
        guard await begin() else { return }
        let capture = MicrophoneCapture()
        self.capture = capture
        do {
            try capture.start { [weak self] samples, rms in
                guard let self, !self.finished else { return }
                guard let samples else { self.finish(.device); return }
                self.capsule?.update(rms)
                self.feed(samples)
            }
        } catch { finish(.device); return }
        capsule = DictationCapsule(screen: screen)
        capsule?.orderFrontRegardless()
        let start = ContinuousClock.now
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !self.released, !self.finished else { return }
                guard self.capture?.running == true else { self.finish(.device); return }
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                    self.finish(.permission); return
                }
                if start.duration(to: .now) >= .seconds(120) { self.keyUp(); return }
            }
        }
    }

    func begin() async -> Bool {
        guard !started, !finished else { return false }
        started = true
        guard let token = await lifecycle.beginOperation(module: .dictation, configRevision: revision) else {
            finish(.unavailable); return false
        }
        guard !finished else { await lifecycle.finishOperation(token: token); return false }
        self.token = token
        let result = await lifecycle.microphone.acquire(owner: .dictation, generation: token.generation) { [weak self] _ in
            Task { @MainActor in self?.cancel() }
        }
        switch result {
        case .failure(let error): finish(.conflict(error)); return false
        case .success(let lease):
            guard !finished else { await lifecycle.microphone.release(lease); return false }
            self.lease = lease
        }
        guard target.onInvalidation == nil else { finish(.target); return false }
        observing = true
        target.onInvalidation = { [weak self] in self?.finish(.target) }
        guard await lifecycle.registerInFlight(token: token, cancel: { [weak self] in
            Task { @MainActor in self?.cancel() }
        }), !finished, (isAXTarget || write("")) else { finish(.unavailable); return false }
        recognition = RollingRecognition(token: token)
        return true
    }

    func feed(_ samples: [Int16]) {
        guard !finished, recognition != nil else { return }
        recognition?.append(samples)
        pump()
        if recognition?.end == 1_920_000 { keyUp() }
    }

    public func keyUp() {
        guard !released, !finished else { return }
        released = true
        guard recognition != nil else { cancel(); return }
        capsule?.orderOut(nil)
        capsule = nil
        timer?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.finish(.unavailable) }
        }
        if let capture {
            capture.stop { [weak self] in self?.freeze() }
            self.capture = nil
        } else { freeze() }
        releaseLease()
    }

    private func freeze() {
        recognition?.freeze()
        pump()
    }

    private var isAXTarget: Bool { target is AXTextInsertionTarget }
    private var finalOnly: Bool { (target as? AXTextInsertionTarget)?.finalOnly == true }

    private func pump() {
        guard !finished, request == nil, let token else { return }
        if let window = recognition?.take() {
            request = Task {
                guard await valid(token) else { cancel(); return }
                let value = try? await asr.transcribe(wav: window.wav, duration: Double(window.frames.count) / 16000)
                guard await valid(token), recognition?.receive(window, value) == true else { cancel(); return }
                request = nil
                if !finalOnly {
                    if !write(recognition?.text ?? "", abortOnFailure: !isAXTarget) && !isAXTarget { return }
                }
                pump()
            }
            return
        }
        guard recognition?.frozen == true else { return }
        deadline?.cancel()
        let failed = recognition?.failed == true
        let recognized = recognition?.text ?? ""
        let original = (finalOnly || range.lastWritten.isEmpty)
            ? recognized
            : (isAXTarget && !recognized.isEmpty ? recognized : range.lastWritten)
        recognition = nil
        guard !failed, !original.isEmpty else { finish(failed ? .unavailable : nil); return }
        request = Task {
            guard await valid(token) else { cancel(); return }
            var final = original
            if let polish {
                if !finalOnly && !isAXTarget && !write(original) { return }
                if !finalOnly && isAXTarget { _ = write(original, abortOnFailure: false) }
                let result = try? await polish.chat(system: "只调整断句、标点和中英间距，保留所有原文、数字、代码和语言。只输出结果。", user: original)
                guard await valid(token) else { cancel(); return }
                if let result, DictationPolishValidator.accepts(original: original, content: result.content,
                                                               finishReason: result.finishReason) {
                    final = result.content
                }
            }
            if let destination = target as? AXTextInsertionTarget {
                if destination.finalOnly || range.lastWritten.isEmpty {
                    do { try await destination.commitFinal(final) }
                    catch {
                        if await valid(token) { finish(.manual(final)) } else { cancel() }
                        return
                    }
                } else if final != range.lastWritten {
                    if !write(final, polish: true, abortOnFailure: false) {
                        if await valid(token) { finish(.manual(final)) } else { cancel() }
                        return
                    }
                }
            } else if final != original {
                _ = write(final, polish: true)
            }
            finish(nil)
        }
    }

    private func valid(_ token: OperationToken) async -> Bool {
        let allowed = await lifecycle.validateCommit(token: token)
        return allowed && !finished && self.token == token && !Task.isCancelled
    }

    private func write(_ text: String, polish: Bool = false, abortOnFailure: Bool = true) -> Bool {
        do {
            let before = try target.snapshot(controlledRange: range.range)
            if !finished, let change = range.change(to: text, observing: before, polish: polish) {
                try target.replace(change, expecting: before)
                guard !finished else { return false }
                let updated = NSRange(location: range.originUTF16, length: text.utf16.count)
                let after = try target.snapshot(controlledRange: updated)
                range.confirm(text, readback: after)
            }
            if !range.isInvalidated && !finished { return true }
        } catch {}
        if abortOnFailure { finish(.target) }
        return false
    }

    private func releaseLease() {
        if let lease { Task { [lifecycle] in await lifecycle.microphone.release(lease) } }
        lease = nil
    }

    public func cancel() { finish(nil) }

    private func finish(_ error: DictationError?) {
        guard !finished else { return }
        finished = true
        range.invalidate()
        if observing { target.onInvalidation = nil }
        capsule?.orderOut(nil)
        capsule = nil
        timer?.cancel()
        deadline?.cancel()
        request?.cancel()
        request = nil
        capture?.stop(drain: nil)
        capture = nil
        recognition = nil
        releaseLease()
        if let token { Task { [lifecycle] in await lifecycle.finishOperation(token: token) } }
        token = nil
        let notify = onFinish
        onFinish = nil
        notify?(error)
    }
}
