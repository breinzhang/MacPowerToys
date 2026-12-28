import AppKit
import Darwin
import Foundation
import MacPowerToysCore
import Testing

@testable import MacPowerToysTranslation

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
        guard ready else {
            close(fd)
            throw POSIXError(.EADDRNOTAVAIL)
        }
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
            guard self.pending(90000) else { throw POSIXError(.ETIMEDOUT) }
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

@Test func selectionGeometry() throws {
    let display = CGRect(x: -1200, y: -200, width: 1200, height: 800)
    let geometry = SelectionGeometry(screen: display)
    #expect(
        SelectionGeometry.appKit(CGRect(x: -1200, y: 400, width: 1200, height: 800), primaryHeight: 1000)
            == display)
    let r = try #require(geometry.selection(CGPoint(x: 50, y: 700), CGPoint(x: -200, y: 400)))
    #expect(r == CGRect(x: -200, y: 400, width: 200, height: 200))
    #expect(geometry.selection(.zero, .zero) == nil)
    let tiny = try #require(geometry.selection(CGPoint(x: -1, y: -199), CGPoint(x: 0, y: -200)))
    #expect(tiny.size == CGSize(width: 8, height: 8))
    let pixels = try #require(geometry.pixels(tiny, width: 1853, height: 1231))
    #expect(pixels.maxX == 1853 && pixels.maxY == 1231)
    #expect(geometry.pixels(display, width: 1853, height: 1231) == CGRect(x: 0, y: 0, width: 1853, height: 1231))
    #expect(geometry.key(123, shift: false, in: r)?.minX == -201)
    #expect(geometry.key(125, shift: true, in: r)?.height == 199)
    #expect(geometry.adjust(r, .topLeft, dx: 500, dy: -500).size == tiny.size)
    #expect(geometry.adjust(r, .move, dx: -3000, dy: -3000).origin == display.origin)
    let handles = [r.minY, r.midY, r.maxY].flatMap { y in
        [r.minX, r.midX, r.maxX].compactMap { x in geometry.hit(CGPoint(x: x, y: y), in: r) }
    }
    #expect(handles == SelectionGeometry.Handle.allCases)
    let panel = geometry.panel(tiny, size: CGSize(width: 80, height: 36))
    #expect(display.contains(panel) && panel.minY > tiny.maxY && panel.maxX == 0)
}

@MainActor private func sample() throws -> CGImage {
    let context = try #require(
        CGContext(
            data: nil, width: 900, height: 170, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor.white)
    context.fill(CGRect(x: 0, y: 0, width: 900, height: 170))
    let line = CTLineCreateWithAttributedString(
        NSAttributedString(
            string: "你好世界 Hello World",
            attributes: [.font: NSFont.systemFont(ofSize: 68), .foregroundColor: NSColor.black]))
    context.textPosition = CGPoint(x: 35, y: 60)
    CTLineDraw(line, context)
    return try #require(context.makeImage())
}

@MainActor @Test func isolatedVision() async throws {
    let env = ProcessInfo.processInfo.environment

    if let root = env["VISION_TEST_DIRECTORY"] {
        let text = try await LocalVisionOCR.recognize(sample()).replacingOccurrences(of: " ", with: "")
        #expect(text.contains("你好世界") && text.contains("HelloWorld"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root).isEmpty)
        print("Vision recognition completed")
        return
    }
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let child = Process()
    child.executableURL = URL(filePath: CommandLine.arguments[0])
    let bundle = try #require(CommandLine.arguments.firstIndex(of: "--test-bundle-path"))
    let path = CommandLine.arguments[bundle + 1]
    child.arguments = [
        "--test-bundle-path", path, "--filter", "isolatedVision", path, "--testing-library", "swift-testing",
    ]
    child.environment = env.merging(["TMPDIR": dir.path + "/", "VISION_TEST_DIRECTORY": dir.path]) { _, new in new
    }
    let output = Pipe()
    child.standardOutput = output
    try child.run()
    await Task.detached { child.waitUntilExit() }.value
    #expect(child.terminationStatus == 0)
    #expect(
        String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains(
            "Vision recognition completed"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
}

@MainActor private func until(_ done: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(90)
    while !done() {
        guard ContinuousClock.now < end else { throw POSIXError(.ETIMEDOUT) }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor @Test func translationLifecycle() async throws {
    let server = try Loopback()
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let credentials = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: credentials)
    _ = await store.load()
    let profile = AIServiceProfile(name: "local", baseURLString: server.url, modelID: "test")
    try await store.upsertProfile(profile, role: .translate)
    try await store.selectActiveProfile(role: .translate, profileID: profile.id)
    let lifecycle = LifecycleCoordinator()
    let session = TranslationSession(lifecycle: lifecycle, store: store, credentials: credentials)
    #expect(await session.begin() == false)
    await lifecycle.markVerifiedActive()
    try #require(await session.begin())
    let app = AXUIElementCreateApplication(getpid())
    let screen = CGRect(x: -900, y: 0, width: 900, height: 170)
    session.stage(
        .init(pid: getpid(), window: app, element: app, range: NSRange(location: 0, length: 1), bounds: screen))
    #expect(session.phase == .textSelected && session.reads == 0 && !server.pending(10))
    session.translate()
    session.translate()
    try await until { session.phase == .idle }
    #expect(session.reads == 1 && session.selection == nil && !server.pending(10))
    try #require(await session.begin())
    session.freeze(try sample(), on: screen, display: nil)
    weak var image: CGImage?
    image = session.frame
    #expect(image != nil)
    session.adjust(screen.insetBy(dx: 12, dy: 10))
    session.adjust(screen.insetBy(dx: 4, dy: 5))
    #expect(session.phase == .adjusting && session.recognitions == 0 && !server.pending(20))
    let response = #"{"choices":[{"message":{"content":"完成"},"finish_reason":"length"}]}"#
    let request = server.respond(response)
    session.translate()
    session.translate()

    try await until { session.phase == .result }
    #expect(session.output == "完成" && session.message.contains("截断"))
    #expect(session.recognitions == 1 && !server.pending(20))
    let wire = try await request.value
    #expect(wire.contains("POST /v1/chat/completions"))
    let json = try #require(
        try JSONSerialization.jsonObject(with: Data(wire.components(separatedBy: "\r\n\r\n").last!.utf8))
            as? [String: Any])
    #expect(Set(json.keys) == ["messages", "model", "stream"])
    let messages = try #require(json["messages"] as? [[String: String]])
    #expect(messages.last?["content"] == session.source && session.source.contains("Hello"))
    session.source = String(repeating: "字", count: 8001)
    session.retry()
    try await until { session.phase == .result }
    #expect(session.message == AIServiceError.inputTooLong.rawValue && !server.pending(10))
    #expect(image == nil)
    session.cancel()
    #expect(image == nil)
    try #require(await session.begin())
    session.freeze(try sample(), on: screen, display: nil)
    weak var processing: CGImage?
    processing = session.frame
    session.adjust(screen)
    session.translate()
    try await until { session.recognitions == 2 }
    session.cancel()
    #expect(processing == nil)
    try #require(await session.begin())
    session.freeze(try sample(), on: screen, display: nil)
    session.adjust(screen)
    session.translate()
    try await until { server.pending(0) }
    let old = server.respond(response, delay: .seconds(1))
    try await until { !server.pending(0) }
    try #require(await session.begin())
    session.freeze(try sample(), on: screen, display: nil)
    session.adjust(screen)
    let fresh = server.respond(response.replacingOccurrences(of: "完成", with: "新结果"))
    session.translate()
    try await until { session.phase == .result }
    _ = try await fresh.value
    _ = try await old.value
    #expect(session.output == "新结果")
    session.source = "Edited"
    session.language = "日语"
    let edited = server.respond(response)
    session.retry()
    try await until { session.phase == .result }
    let payload = try await edited.value
    #expect(payload.contains("Edited") && payload.contains("日语"))
    session.cancel()
    for action in 0...3 {
        try #require(await session.begin())
        session.freeze(try sample(), on: screen, display: nil)
        weak var retained: CGImage?
        retained = session.frame
        session.adjust(screen)
        if action == 0 {
            #expect((ContinuousClock.now.duration(to: session.deadline)) > .seconds(119))
            session.expire(at: session.deadline - .seconds(1))
            #expect(retained != nil)
            session.expire(at: session.deadline)
        } else {
            session.translate()
            try await until { server.pending(0) }
            let late = server.respond(response, delay: .milliseconds(350))
            try await until { !server.pending(0) }
            switch action {
            case 1: await lifecycle.bumpConfigRevision(for: .translation)
            case 2: await lifecycle.setModuleEnabled(.translation, enabled: false)
            default: await lifecycle.enterSuspension(.screenLocked)
            }
            try await until { session.phase == .idle }
            if action == 2 { await lifecycle.setModuleEnabled(.translation, enabled: true) }
            _ = try await late.value
        }
        #expect(session.output.isEmpty && session.phase == .idle && retained == nil)
    }
}

@MainActor @Test func selectionCanvasKeyboardAndFractionalEdges() async throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let session = TranslationSession(
        lifecycle: lifecycle, store: SettingsStore(directory: directory),
        credentials: DirectoryCredentials(root: directory))
    try #require(await session.begin())
    let screen = CGRect(x: -99.9, y: -99.9, width: 300, height: 300)
    let geometry = SelectionGeometry(screen: screen)
    let edge = CGRect(x: 167.8, y: 167.8, width: 32.3, height: 32.3)
    #expect(edge.maxX > screen.maxX && edge.maxY > screen.maxY)
    session.freeze(try sample(), on: screen, display: nil)
    session.adjust(edge)
    #expect(session.phase == .adjusting && screen.contains(session.rect))
    let moved = geometry.adjust(CGRect(x: -15, y: -15, width: 32.3, height: 32.3), .move, dx: 500, dy: 500)
    #expect(moved.maxX <= screen.maxX && moved.maxY <= screen.maxY)
    let drag = try #require(geometry.selection(CGPoint(x: 250, y: 250), CGPoint(x: -18.2, y: -35.1)))
    #expect(screen.contains(drag))
    session.adjust(drag)
    let canvas = SelectionCanvas(session, screen: screen)
    #expect(canvas.acceptsFirstResponder && canvas.needsPanelToBecomeKey)
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
        canvas.keyDown(with: event)
    }
    try press(123, [])
    #expect(session.rect.minX == drag.minX - 1)
    try press(125, .shift)
    #expect(abs(session.rect.height - (drag.height - 1)) < 0.000001)
    try press(53, [])
    #expect(session.phase == .idle && session.frame == nil)
}

@MainActor @Test func selectionSubroleSafety() {
    #expect(SelectionReader.permitsSubrole(.attributeUnsupported, nil))
    #expect(SelectionReader.permitsSubrole(.noValue, nil))
    #expect(SelectionReader.permitsSubrole(.success, "AXSearchField"))
    #expect(!SelectionReader.permitsSubrole(.success, kAXSecureTextFieldSubrole))
    #expect(!SelectionReader.permitsSubrole(.success, "AXPasswordField"))
    #expect(!SelectionReader.permitsSubrole(.success, nil))
    #expect(!SelectionReader.permitsSubrole(.cannotComplete, nil))
}

@MainActor @Test func selectedTextSurvivesFocusLoss() async throws {
    let server = try Loopback()
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let credentials = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: credentials)
    _ = await store.load()
    let profile = AIServiceProfile(name: "local", baseURLString: server.url, modelID: "test")
    try await store.upsertProfile(profile, role: .translate)
    try await store.selectActiveProfile(role: .translate, profileID: profile.id)
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let session = TranslationSession(lifecycle: lifecycle, store: store, credentials: credentials)
    try #require(await session.begin())
    let app = AXUIElementCreateApplication(getpid())
    let anchor = CGRect(x: 30, y: 60, width: 80, height: 18)
    session.stage(
        .init(
            pid: getpid(), window: app, element: app, range: NSRange(location: 0, length: 5),
            bounds: anchor))
    let (operation, _) = try #require(session.takeSelection())
    #expect(session.selection == nil && session.rect == anchor)
    #expect(session.takeSelection() == nil)
    let response = #"{"choices":[{"message":{"content":"译文"},"finish_reason":"stop"}]}"#
    let first = server.respond(response, delay: .milliseconds(450))
    session.submitSelectedText("Hello", operation: operation)
    #expect(session.phase == .translating && session.source == "Hello" && session.output.isEmpty)
    try await until { session.phase != .translating }
    try #require(session.phase == .result && session.output == "译文")
    #expect(try await first.value.contains("Hello"))
    session.source = "Edited original"
    session.language = "日语"
    let failed = server.respond("{}", status: 500)
    session.retry()
    try await until { session.phase != .translating }
    let request = try await failed.value
    #expect(request.contains("Edited original") && request.contains("日语"))
    try #require(session.phase == .result && session.message == AIServiceError.server.rawValue)
    let retried = server.respond(response)
    session.retry()
    try await until { session.phase != .translating }
    #expect(try await retried.value.contains("Edited original"))
    #expect(session.output == "译文" && session.selection == nil && session.recognitions == 0)
    session.cancel()
}

@MainActor @Test func resultPanelResizeGeometry() {
    let minSize = TranslationResult.minSize
    let display = CGRect(x: -1200, y: -200, width: 1200, height: 800)
    let geometry = SelectionGeometry(screen: display)
    let initial = CGRect(x: -900, y: 0, width: 444, height: 402)

    let enlarged = geometry.resizedPanel(initial, dx: 120, dy: -80, minSize: minSize)
    #expect(enlarged == CGRect(x: -900, y: -80, width: 564, height: 482))
    #expect(enlarged.minX == initial.minX && enlarged.maxY == initial.maxY)

    let shrunk = geometry.resizedPanel(initial, dx: -500, dy: 500, minSize: minSize)
    #expect(shrunk.size == minSize)
    #expect(shrunk.minX == initial.minX && shrunk.maxY == initial.maxY)

    let clamped = geometry.resizedPanel(initial, dx: 1500, dy: -1500, minSize: minSize)
    #expect(clamped == CGRect(x: -900, y: -200, width: 900, height: 602))
    #expect(display.contains(clamped))
    #expect(clamped.minX == initial.minX && clamped.maxY == initial.maxY)

    let fractional = CGRect(x: -99.9, y: -99.9, width: 300, height: 300)
    let fractionalGeometry = SelectionGeometry(screen: fractional)
    let fractionalInitial = CGRect(x: -49.8, y: -20.1, width: 150, height: 150)
    let fractionalClamped = fractionalGeometry.resizedPanel(
        fractionalInitial, dx: 500, dy: -500, minSize: CGSize(width: 120, height: 100)
    )
    #expect(fractional.contains(fractionalClamped))
    #expect(fractionalClamped.minX == fractionalInitial.minX && fractionalClamped.maxY == fractionalInitial.maxY)

    let smallScreen = CGRect(x: 0, y: 0, width: 260, height: 240)
    let smallClamped = SelectionGeometry(screen: smallScreen).resizedPanel(
        smallScreen, dx: 100, dy: -100, minSize: minSize
    )
    #expect(smallClamped == smallScreen)
}

@MainActor @Test func translationResultContainerBottomRightResize() throws {
    _ = NSApplication.shared
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let session = TranslationSession(
        lifecycle: LifecycleCoordinator(),
        store: SettingsStore(directory: directory),
        credentials: DirectoryCredentials(root: directory)
    )
    let screenBounds = CGRect(x: 100, y: 100, width: 800, height: 600)
    let initialFrame = CGRect(x: 200, y: 200, width: 444, height: 402)
    let panel = OverlayPanel(initialFrame, input: true)
    var resizedSizes: [CGSize] = []
    var interactionCount = 0
    let container = TranslationResultContainerView(
        rootView: TranslationResult(session: session),
        minSize: TranslationResult.minSize,
        onResize: { resizedSizes.append($0) },
        onInteraction: { interactionCount += 1 }
    )
    container.resizeHandle.screenBoundsProvider = { _ in screenBounds }
    panel.contentView = container
    container.layoutSubtreeIfNeeded()

    let handleSize = TranslationResultContainerView.handleSize
    #expect(container.hostingView.frame == container.bounds)
    #expect(container.resizeHandle.frame == CGRect(x: 444 - handleSize, y: 0, width: handleSize, height: handleSize))
    #expect(container.resizeHandle.acceptsFirstMouse(for: nil))
    #expect(container.resizeHandle.accessibilityRole() == .growArea)

    let start = CGPoint(x: 635, y: 210)
    let enlargedPoint = CGPoint(x: 735, y: 150)
    container.resizeHandle.beginResize(window: panel, screenPoint: start)
    container.resizeHandle.updateResize(window: panel, screenPoint: enlargedPoint)
    container.resizeHandle.endResize(window: panel, screenPoint: enlargedPoint, localPoint: CGPoint(x: 10, y: 10))
    container.layoutSubtreeIfNeeded()

    #expect(panel.frame == CGRect(x: 200, y: 140, width: 544, height: 462))
    #expect(panel.frame.minX == initialFrame.minX && panel.frame.maxY == initialFrame.maxY)
    #expect(container.hostingView.frame == container.bounds)
    #expect(container.resizeHandle.frame == CGRect(x: 544 - handleSize, y: 0, width: handleSize, height: handleSize))
    #expect(resizedSizes.last == CGSize(width: 544, height: 462))
    #expect(interactionCount >= 2)

    let shrunkPoint = CGPoint(x: start.x - 400, y: start.y + 400)
    container.resizeHandle.beginResize(window: panel, screenPoint: start)
    container.resizeHandle.updateResize(window: panel, screenPoint: shrunkPoint)
    container.resizeHandle.endResize(window: panel, screenPoint: shrunkPoint, localPoint: .zero)
    container.layoutSubtreeIfNeeded()

    #expect(panel.frame.size == TranslationResult.minSize)
    #expect(panel.frame.minX == initialFrame.minX && panel.frame.maxY == initialFrame.maxY)
    #expect(container.hostingView.frame == container.bounds)
    #expect(
        container.resizeHandle.frame
            == CGRect(x: TranslationResult.minSize.width - handleSize, y: 0, width: handleSize, height: handleSize))
    #expect(resizedSizes.last == TranslationResult.minSize)

    let overflowPoint = CGPoint(x: start.x + 1000, y: start.y - 1000)
    container.resizeHandle.beginResize(window: panel, screenPoint: start)
    container.resizeHandle.updateResize(window: panel, screenPoint: overflowPoint)
    container.resizeHandle.endResize(window: panel, screenPoint: overflowPoint, localPoint: CGPoint(x: -10, y: -10))
    container.layoutSubtreeIfNeeded()

    #expect(panel.frame == CGRect(x: 200, y: 100, width: 700, height: 502))
    #expect(screenBounds.contains(panel.frame))
    #expect(panel.frame.minX == initialFrame.minX && panel.frame.maxY == initialFrame.maxY)
    #expect(container.hostingView.frame == container.bounds)
    #expect(container.resizeHandle.frame == CGRect(x: 700 - handleSize, y: 0, width: handleSize, height: handleSize))
    #expect(resizedSizes.last == CGSize(width: 700, height: 502))

    panel.contentView = nil
}
