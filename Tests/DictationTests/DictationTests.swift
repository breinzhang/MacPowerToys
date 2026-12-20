import AVFoundation
import AppKit
import MacPowerToysCore
@testable import MacPowerToysDictation
import Testing

@Test func screenPlacement() {
    let screen = CGRect(x: -1500, y: -500, width: 1500, height: 900)
    for (left, bottom) in [(0, 60), (0, 0), (70, 1), (0, 1)] {
        let visible = CGRect(x: -1500 + left, y: -500 + bottom, width: 1500 - left, height: 860 - bottom)
        let rect = DictationCapsuleGeometry.frame(visibleFrame: visible, screenFrame: screen)
        #expect(visible.contains(rect))
        #expect(rect.midX == visible.midX)
        #expect(rect.size == CGSize(width: 96, height: 22))
        #expect(rect.minY == visible.minY + (bottom > 1 ? 10 : 24))
    }
}

@Test func polishGuards() {
    let source = "请检查Swift函数load_data42和四十二个API共123个结果"
    let good = "请检查 Swift 函数 load_data42 和四十二个 API，共 123 个结果。"
    #expect(DictationPolishValidator.accepts(original: source, content: good, finishReason: "stop"))
    #expect(!DictationPolishValidator.accepts(original: source, content: good, finishReason: "length"))
    for content in ["", "我没有收到需要添加标点的文本", good + "明天提交", good.replacing("四十", with: "五十"),
                    good.replacing("123", with: "12"), good.replacing("_", with: "-"), good.replacing("API", with: "A PI")] {
        #expect(!DictationPolishValidator.accepts(original: source, content: content, finishReason: "stop"))
    }
}

@MainActor private final class TextTarget: TextInsertionTargetProtocol {
    let view: NSTextView
    let id = UUID()
    var revision: UInt64 = 0
    var onInvalidation: (@MainActor () -> Void)?
    var changes: [NSRange] = []
    var controlled: NSRange

    init() {
        _ = NSApplication.shared
        view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 90))
        view.string = "前🙂原文后👩‍💻"
        controlled = NSRange(location: 3, length: 2)
        view.setSelectedRange(controlled)
    }

    func snapshot(controlledRange: NSRange?) throws -> InputSnapshot {
        let range = controlledRange ?? view.selectedRange()
        let text = view.string as NSString
        guard NSMaxRange(range) <= text.length else { throw DictationError.target }
        let context = text.substring(to: range.location) + text.substring(from: NSMaxRange(range))
        return InputSnapshot(identity: id, revision: revision, selection: view.selectedRange(),
                             controlledText: text.substring(with: range), surroundings: Data(context.utf8),
                             writableAndFocusedWithoutComposition: view.isEditable && !view.hasMarkedText())
    }

    func replace(_ change: InputChange, expecting: InputSnapshot) throws {
        guard try snapshot(controlledRange: controlled) == expecting else { throw DictationError.target }
        view.insertText(change.replacement, replacementRange: change.range)
        changes.append(change.range)
        controlled.length += change.replacement.utf16.count - change.range.length
        revision += 1
    }
}

@Test @MainActor func characterOffsetsAndInvalidation() throws {
    for focus in [false, true] {
        let target = TextTarget()
        var state = try #require(InputRangeStateMachine(target.snapshot(controlledRange: nil)))
        let original = try target.snapshot(controlledRange: state.range)
        #expect(state.change(to: " ", observing: original) == nil)
        let text = "中文👨‍👩‍👧‍👦Swift错"
        let change = try #require({ state.change(to: text, observing: original) }())
        try target.replace(change, expecting: original)
        let current = try target.snapshot(controlledRange: target.controlled)
        state.confirm(text, readback: current)
        let correction = try #require({ state.change(to: "中文👨‍👩‍👧‍👦Swift对", observing: current) }())
        #expect(correction.range == NSRange(location: 3 + text.utf16.count - 1, length: 1))
        if focus { target.view.isEditable = false }
        else { target.view.textStorage?.replaceCharacters(in: NSRange(location: 3, length: 1), with: "改") }
        let altered = try target.snapshot(controlledRange: state.range)
        #expect(state.change(to: "新", observing: altered) == nil)
        #expect(state.change(to: "新", observing: current) == nil)
        #expect(state.isInvalidated)
    }
}

@Test func sequenceAndWindowBounds() async throws {
    let life = LifecycleCoordinator()
    await life.markVerifiedActive()
    let token = try #require(await life.beginOperation(module: .dictation, configRevision: 0))
    var rolling = RollingRecognition(token: token)
    rolling.append(Array(repeating: 1, count: 11200))
    let first = try #require({ rolling.take() }())
    rolling.append(Array(repeating: 2, count: 280000))
    #expect(rolling.take() == nil)
    #expect({ rolling.receive(first, "好的好的") }())
    let next = try #require({ rolling.take() }())
    #expect(next.frames == 0..<128000)
    #expect({ !rolling.receive(first, "旧") }())
    let other = try #require(await life.beginOperation(module: .dictation, configRevision: 0))
    #expect({ !rolling.receive(SpeechWindow(token: other, sequence: next.sequence, frames: next.frames, samples: []), "旧") }())
    #expect({ rolling.receive(next, "好的好的今天我们检查") }())
    let shifted = try #require({ rolling.take() }())
    #expect(shifted.frames == 112000..<240000)
    #expect({ rolling.receive(shifted, "检查文件好的好的") }())
    #expect(rolling.text == "好的好的今天我们检查文件好的好的")
    #expect(RollingRecognition.aligned("好的", overlap: "") == "好的")
}

@MainActor private func waitUntil(_ condition: () -> Bool, seconds: Int = 4) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        if ContinuousClock.now > end { throw POSIXError(.ETIMEDOUT) }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Test @MainActor func loopbackRangeAndPolish() async throws {
    for mode in ["off", "on", "refusal"] {
        let listener = try DictationListener()
        let life = LifecycleCoordinator()
        await life.markVerifiedActive()
        let target = TextTarget()
        let session = try DictationSession(lifecycle: life, target: target, revision: 0,
                                           asr: listener.client(.dictationASR),
                                           polish: mode == "off" ? nil : listener.client(.dictationPolish))
        try #require(await session.begin())
        let first = listener.respond(#"{"text":"好的好的Swift错"}"#, delay: .milliseconds(120))
        session.feed(Array(repeating: 1, count: 11200))
        for _ in 0..<25 { session.feed(Array(repeating: 2, count: 6400)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!listener.pending(0))
        #expect(try await first.value.contains("RIFF"))
        let second = listener.respond(#"{"text":"好的好的Swift版本四十二检查"}"#)
        #expect(try await second.value.contains("WAVE"))
        let tail = listener.respond(#"{"text":"检查文件"}"#)
        _ = try await tail.value
        try await waitUntil { target.changes.count == 3 }
        #expect(target.changes[1] == NSRange(location: 12, length: 1))
        let raw = "好的好的Swift版本四十二检查文件"
        #expect(target.view.string == "前🙂" + raw + "后👩‍💻")
        #expect(!listener.pending(0))
        session.keyUp()
        if mode != "off" {
            let content = mode == "on" ? "好的好的，Swift 版本四十二检查文件。" : "请提供原文"
            let chat = listener.respond(#"{"choices":[{"message":{"content":"\#(content)"},"finish_reason":"stop"}]}"#)
            let request = try await chat.value
            #expect(request.hasPrefix("POST /v1/chat/completions "))
            #expect(request.contains(raw))
            #expect(!request.contains("前🙂"))
        }
        try await waitUntil { session.finished }
        let expected = mode == "on" ? "好的好的，Swift 版本四十二检查文件。" : raw
        #expect(target.view.string == "前🙂" + expected + "后👩‍💻")
        #expect(target.changes.count == (mode == "on" ? 4 : 3))
        if mode == "on" { #expect(target.changes.last == NSRange(location: 3, length: raw.utf16.count)) }
        #expect(!listener.pending(20))
    }
}

@Test @MainActor func silenceAndTail() async throws {
    let listener = try DictationListener()
    let life = LifecycleCoordinator()
    await life.markVerifiedActive()
    let target = TextTarget()
    let session = try DictationSession(lifecycle: life, target: target, revision: 0,
                                       asr: listener.client(.dictationASR), polish: nil)
    try #require(await session.begin())
    let first = listener.respond(#"{"text":""}"#)
    session.feed(Array(repeating: 0, count: 11200))
    _ = try await first.value
    session.feed([1, 2])
    session.keyUp()
    let tail = listener.respond(#"{"text":" "}"#)
    _ = try await tail.value
    try await waitUntil { session.finished }
    #expect(target.view.string == "前🙂原文后👩‍💻")
    #expect(target.changes.isEmpty)
}

@Test @MainActor func mutualExclusionAndSuspension() async throws {
    let listener = try DictationListener()
    for reason in [SystemSuspensionReason.sleep, .screenLocked, .sessionResigned] {
        let life = LifecycleCoordinator()
        await life.markVerifiedActive()
        let lease = try await life.microphone.acquire(owner: .recording, generation: 1) { _ in }.get()
        let target = TextTarget()
        func session() throws -> DictationSession {
            try DictationSession(lifecycle: life, target: target, revision: 0,
                                 asr: listener.client(.dictationASR), polish: listener.client(.dictationPolish))
        }
        let denied = try session()
        #expect(await denied.begin() == false)
        #expect(await life.microphone.currentLease == lease)
        await life.microphone.release(lease)
        let active = try session()
        try #require(await active.begin())
        #expect(await life.microphone.currentLease?.owner == .dictation)
        await life.enterSuspension(reason)
        try await waitUntil { active.finished }
        #expect(await life.microphone.currentLease == nil)
        #expect(!listener.pending(0))
    }
}

@Test @MainActor func polishTimeoutPreservesOriginal() async throws {
    let listener = try DictationListener()
    let life = LifecycleCoordinator()
    await life.markVerifiedActive()
    let target = TextTarget()
    let session = try DictationSession(lifecycle: life, target: target, revision: 0,
                                       asr: listener.client(.dictationASR), polish: listener.client(.dictationPolish))
    try #require(await session.begin())
    session.feed([1, 2, 3])
    session.keyUp()
    _ = try await listener.respond(#"{"text":"保留"}"#).value
    let chat = listener.respond(#"{"choices":[{"message":{"content":"保留。"},"finish_reason":"stop"}]}"#,
                                delay: .seconds(32))
    try await waitUntil({ session.finished }, seconds: 35)
    #expect(try await chat.value.hasPrefix("POST /v1/chat/completions "))
    #expect(target.view.string == "前🙂保留后👩‍💻")
    #expect(target.changes.count == 1)
    #expect(!listener.pending(20))
}

@Test @MainActor func lateResponseAfterConfigChange() async throws {
    let listener = try DictationListener()
    let life = LifecycleCoordinator()
    await life.markVerifiedActive()
    let target = TextTarget()
    let session = try DictationSession(lifecycle: life, target: target, revision: 0,
                                       asr: listener.client(.dictationASR), polish: listener.client(.dictationPolish))
    try #require(await session.begin())
    session.feed(Array(repeating: 1, count: 11200))
    try await waitUntil { listener.pending(0) }
    let late = listener.respond(#"{"text":"过期"}"#, delay: .milliseconds(200))
    try await Task.sleep(for: .milliseconds(50))
    await life.bumpConfigRevision(for: .dictation)
    _ = try await late.value
    try await waitUntil { session.finished }
    #expect(target.changes.isEmpty)
    #expect(!listener.pending(20))
}

@Test(arguments: [0, 6400]) @MainActor
func boundaryFailureRecovers(extraFrames: Int) async throws {
    let listener = try DictationListener()
    let life = LifecycleCoordinator()
    await life.markVerifiedActive()
    let target = TextTarget()
    let session = try DictationSession(lifecycle: life, target: target, revision: 0,
                                       asr: listener.client(.dictationASR), polish: nil)
    try #require(await session.begin())
    session.feed(Array(repeating: 1, count: 112000))
    _ = try await listener.respond(#"{"text":"好的好的今天检查文件"}"#).value
    try await waitUntil { target.changes.count == 1 }
    session.feed(Array(repeating: 1, count: 16000))
    _ = try await listener.respond("{}", status: 500).value
    if extraFrames > 0 { session.feed(Array(repeating: 1, count: extraFrames)) }
    session.keyUp()
    let request = try await listener.respond(#"{"text":"文件然后保存"}"#).value
    #expect(request.contains(String(repeating: "\u{1}\u{0}", count: 32000 + extraFrames)))
    try await waitUntil { session.finished }
    #expect(target.view.string == "前🙂好的好的今天检查文件然后保存后👩‍💻")
}

@Test @MainActor func stereoResamplingAndDrain() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
    buffer.frameLength = 4800
    let channels = try #require(buffer.floatChannelData)
    for index in 0..<4800 {
        let tone = Float(sin(Double(index) * .pi / 24)) * 0.5
        channels[0][index] = tone
        channels[1][index] = tone
    }
    var frames = 0
    var peak = 0.0
    var drained = false
    let converter = try #require(DictationPCMConverter(input: format) { samples, level in
        #expect(samples != nil)
        frames += samples?.count ?? 0
        peak = max(peak, level)
    })
    converter.enqueue(buffer)
    converter.drain { drained = true }
    try await waitUntil { drained }
    #expect(frames == 1600)
    #expect((0.3...0.4).contains(peak))
}

@Test @MainActor func escapeAndFocusPreserveDraft() async throws {
    for focus in [true, false] {
        let listener = try DictationListener()
        let life = LifecycleCoordinator()
        await life.markVerifiedActive()
        let target = TextTarget()
        let session = try DictationSession(lifecycle: life, target: target, revision: 0,
                                           asr: listener.client(.dictationASR), polish: listener.client(.dictationPolish))
        try #require(await session.begin())
        session.feed(Array(repeating: 1, count: 11200))
        _ = try await listener.respond(#"{"text":"草稿"}"#).value
        try await waitUntil { target.changes.count == 1 }
        if focus { target.onInvalidation?() } else { session.cancel() }
        session.keyUp()
        #expect(session.finished)
        #expect(target.view.string == "前🙂草稿后👩‍💻")
        #expect(!listener.pending(30))
    }
}

@Test @MainActor func cancelQueuedAudioReleasesConverter() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
    buffer.frameLength = 1024
    let channels = try #require(buffer.floatChannelData)
    for channel in 0..<2 { channels[channel].update(repeating: 0.25, count: 1024) }
    weak var released: DictationPCMConverter?
    do {
        let converter = try #require(DictationPCMConverter(input: format) { _, _ in
            Issue.record("取消后仍收到音频")
        })
        released = converter
        for _ in 0..<64 { converter.enqueue(buffer) }
        converter.cancel()
    }
    try await waitUntil { released == nil }
}

@Test func englishEndPunctuation() {
    for mark in ["?", "!"] {
        #expect(DictationPolishValidator.accepts(original: "Are you ready", content: "Are you ready" + mark,
                                                 finishReason: "stop"))
        #expect(!DictationPolishValidator.accepts(original: "item" + mark + ".value", content: "item.value",
                                                  finishReason: "stop"))
    }
}
