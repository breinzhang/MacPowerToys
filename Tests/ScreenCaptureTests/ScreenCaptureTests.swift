import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MacPowerToysCore
@testable import MacPowerToysScreenCapture
import Testing

private func makeSolidImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

private func makePatternedTallImage(width: Int, height: Int) throws -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        let band = y / 18
        for x in 0..<width {
            let offset = (y * width + x) * 4
            let wave = Int((sin(Double(x) * 0.08 + Double(y) * 0.03) + 1.0) * 80)
            let stripe = ((x / 16) + band) % 2 == 0 ? 40 : 0
            pixels[offset] = UInt8((band * 37 + wave + stripe) % 256)
            pixels[offset + 1] = UInt8((y * 3 + x / 2) % 256)
            pixels[offset + 2] = UInt8(((band * 73) ^ (x & 0x7F)) % 256)
            pixels[offset + 3] = 255
        }
    }
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    return try #require(CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    ))
}

private func makeCompositeFrame(
    header: CGImage?,
    bodySource: CGImage,
    bodyYOffset: Int,
    bodyHeight: Int,
    footer: CGImage?
) throws -> CGImage {
    let width = bodySource.width
    let headerH = header?.height ?? 0
    let footerH = footer?.height ?? 0
    let totalH = headerH + bodyHeight + footerH
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: totalH,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    let bodyCrop = try #require(bodySource.cropping(to: CGRect(x: 0, y: bodyYOffset, width: width, height: bodyHeight)))
    if let header {
        context.draw(header, in: CGRect(x: 0, y: totalH - headerH, width: width, height: headerH))
    }
    context.draw(bodyCrop, in: CGRect(x: 0, y: footerH, width: width, height: bodyHeight))
    if let footer {
        context.draw(footer, in: CGRect(x: 0, y: 0, width: width, height: footerH))
    }
    return try #require(context.makeImage())
}

private func pixelRGBA(_ image: CGImage, x: Int, yFromTop: Int) throws -> (UInt8, UInt8, UInt8, UInt8) {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var buf = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
        data: &buf,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    let crop = try #require(image.cropping(to: CGRect(x: x, y: yFromTop, width: 1, height: 1)))
    context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (buf[0], buf[1], buf[2], buf[3])
}

@Test func geometryConversionsWindowSnapAndPanelPlacement() throws {
    let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let geometry = CaptureGeometry(screen: screen)

    // Round-trip global AppKit <-> flipped local coordinates on secondary left display.
    let local = CGRect(x: 100, y: 120, width: 300, height: 200)
    let global = geometry.toAppKitGlobal(local)
    #expect(global == CGRect(x: -1340, y: 580, width: 300, height: 200))
    #expect(geometry.toFlippedLocal(global) == local)

    // Retina 2x crop calculation.
    let pixelCrop = try #require(geometry.pixelCropRect(for: local, imageWidth: 2880, imageHeight: 1800))
    #expect(pixelCrop == CGRect(x: 200, y: 240, width: 600, height: 400))

    // Arrow key nudge: 1px normal, 10px with shift.
    #expect(geometry.nudge(local, keyCode: 124, shift: false) == CGRect(x: 101, y: 120, width: 300, height: 200))
    #expect(geometry.nudge(local, keyCode: 125, shift: true) == CGRect(x: 100, y: 130, width: 300, height: 200))

    // Window snapping picks frontmost matching candidate clipped to screen.
    let front = WindowCandidate(windowID: 1, frame: CGRect(x: -1300, y: 500, width: 200, height: 200))
    let back = WindowCandidate(windowID: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
    let snapped = try #require(geometry.windowAt(CGPoint(x: 200, y: 300), candidates: [front, back]))
    #expect(snapped == CGRect(x: 140, y: 200, width: 200, height: 200))

    // Side preview flips to left when selection is near right edge.
    let nearRight = CGRect(x: -320, y: 200, width: 300, height: 400)
    let previewFrame = geometry.sidePreviewFrame(beside: nearRight, size: CGSize(width: 240, height: 400), visibleScreen: screen)
    #expect(previewFrame.maxX <= nearRight.minX)
}

@Test func annotationDocumentUndoRedoMoveDeleteAndRendering() throws {
    var doc = AnnotationDocument()
    let rectItem = AnnotationItem(kind: .rectangle(CGRect(x: 20, y: 20, width: 100, height: 80)), color: .red, lineWidth: 4)
    let arrowItem = AnnotationItem(kind: .arrow(start: CGPoint(x: 10, y: 150), end: CGPoint(x: 140, y: 150)), color: .blue, lineWidth: 4)
    let mosaicItem = AnnotationItem(kind: .mosaicRect(CGRect(x: 150, y: 20, width: 60, height: 60), effect: .pixelate), color: .red, lineWidth: 4)
    let textItem = AnnotationItem(kind: .text(origin: CGPoint(x: 30, y: 180), content: "Hello", fontSize: 20), color: .green, lineWidth: 2)

    doc.append(rectItem)
    doc.append(arrowItem)
    doc.append(mosaicItem)
    doc.append(textItem)
    #expect(doc.items.count == 4)
    #expect(doc.canUndo)

    // Hit test rectangle border & move with undo/redo.
    let hit = try #require(doc.hitTest(CGPoint(x: 20, y: 60)))
    #expect(hit.id == rectItem.id)
    doc.selectedID = hit.id
    doc.beginMoveMutation()
    doc.replaceItem(hit.translated(dx: 15, dy: 10))
    if case .rectangle(let moved) = doc.items[0].kind {
        #expect(moved == CGRect(x: 35, y: 30, width: 100, height: 80))
    } else {
        Issue.record("预期为矩形标注")
    }

    let firstUndo = doc.undo()
    #expect(firstUndo)
    if case .rectangle(let restored) = doc.items[0].kind {
        #expect(restored == CGRect(x: 20, y: 20, width: 100, height: 80))
    }
    let firstRedo = doc.redo()
    #expect(firstRedo)

    // Delete selected item and restore via undo.
    doc.selectedID = arrowItem.id
    let deleted = doc.deleteSelected()
    #expect(deleted)
    #expect(doc.items.count == 3)
    let secondUndo = doc.undo()
    #expect(secondUndo)
    #expect(doc.items.count == 4)

    // Render onto a real 2x Retina CGImage and verify pixels changed at drawn coordinates.
    let base = try makePatternedTallImage(width: 480, height: 480)
    let rendered = try #require(AnnotationRenderer.renderFinalImage(
        baseImage: base,
        logicalSize: CGSize(width: 240, height: 240),
        items: doc.items
    ))
    #expect(rendered.width == 480)
    #expect(rendered.height == 480)
    // Moved rect top-left corner at logical (35, 30) -> pixel (70, 60) should be red.
    let px = try pixelRGBA(rendered, x: 70, yFromTop: 60)
    #expect(px.0 > 200 && px.1 < 100 && px.2 < 100)
}

@Test func captureStorageSavesAtomicallyWithCollisionSuffixes() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ScreenCaptureTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let image = try makeSolidImage(width: 120, height: 80, r: 40, g: 120, b: 220)
    let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)

    let first = try CaptureStorage.save(image, to: dir, format: .png, date: fixedDate)
    let second = try CaptureStorage.save(image, to: dir, format: .png, date: fixedDate)
    let jpeg = try CaptureStorage.save(image, to: dir, format: .jpeg, jpegQuality: 0.85, date: fixedDate)

    #expect(first.lastPathComponent.hasPrefix("Screenshot_"))
    #expect(first.pathExtension == "png")
    #expect(second.lastPathComponent.hasSuffix("-1.png"))
    #expect(jpeg.pathExtension == "jpg")

    for url in [first, second, jpeg] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 120)
        #expect(decoded.height == 80)
    }
}

@Test func scrollStitcherStitchesPlainAndStickyHeaderFramesAccurately() throws {
    let document = try makePatternedTallImage(width: 320, height: 1200)

    // 1. Plain vertical scrolling.
    let plain = ScrollStitcher(maxHeightPixels: 5000)
    let frameH = 360
    let offsets = [0, 90, 180, 270, 360]
    for (idx, offset) in offsets.enumerated() {
        let slice = try #require(document.cropping(to: CGRect(x: 0, y: offset, width: 320, height: frameH)))
        let outcome = plain.append(frame: slice)
        if idx == 0 {
            #expect(outcome == .initialized(totalHeight: frameH))
        } else {
            #expect(outcome == .appended(deltaY: 90, totalHeight: frameH + idx * 90))
        }
    }
    // Duplicate frame reports unchanged.
    let dup = try #require(document.cropping(to: CGRect(x: 0, y: 360, width: 320, height: frameH)))
    #expect(plain.append(frame: dup) == .unchanged)

    // Non-overlapping jump reports overlapLost and preserves previous height.
    let jump = try #require(document.cropping(to: CGRect(x: 0, y: 820, width: 320, height: frameH)))
    #expect(plain.append(frame: jump) == .overlapLost)
    #expect(plain.totalHeightPixels == frameH + 360)

    // Resuming with a valid overlapping frame succeeds.
    let resume = try #require(document.cropping(to: CGRect(x: 0, y: 440, width: 320, height: frameH)))
    #expect(plain.append(frame: resume) == .appended(deltaY: 80, totalHeight: frameH + 440))

    let finalPlain = try #require(plain.buildImage())
    #expect(finalPlain.width == 320)
    #expect(finalPlain.height == frameH + 440)
    let preview = try #require(plain.buildPreviewImage(maxWidth: 160))
    #expect(preview.width == 160)

    // 2. Scrolling with fixed sticky header (40px) and fixed sticky footer (32px).
    let header = try makeSolidImage(width: 320, height: 40, r: 30, g: 45, b: 90)
    let footer = try makeSolidImage(width: 320, height: 32, r: 90, g: 30, b: 45)
    let sticky = ScrollStitcher(maxHeightPixels: 5000)
    let bodyH = 288 // 40 + 288 + 32 = 360
    for (idx, offset) in [0, 72, 144, 216].enumerated() {
        let frame = try makeCompositeFrame(header: header, bodySource: document, bodyYOffset: offset, bodyHeight: bodyH, footer: footer)
        let outcome = sticky.append(frame: frame)
        if idx == 0 {
            #expect(outcome == .initialized(totalHeight: 360))
        } else {
            #expect(outcome == .appended(deltaY: 72, totalHeight: 360 + idx * 72))
        }
    }
    #expect(sticky.stickyTopRows == 40)
    #expect(sticky.stickyBottomRows == 32)
    let finalSticky = try #require(sticky.buildImage())
    #expect(finalSticky.height == 360 + 216)

    // Verify header color only at top, footer color at bottom, no duplicated header in the middle.
    let topPx = try pixelRGBA(finalSticky, x: 50, yFromTop: 10)
    #expect(topPx.0 == 30 && topPx.1 == 45 && topPx.2 == 90)
    let bottomPx = try pixelRGBA(finalSticky, x: 50, yFromTop: finalSticky.height - 10)
    #expect(bottomPx.0 == 90 && bottomPx.1 == 30 && bottomPx.2 == 45)

    // 3. Respects maxHeightPixels limit.
    let limited = ScrollStitcher(maxHeightPixels: 1000)
    let firstFrame = try #require(document.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 400)))
    #expect(limited.append(frame: firstFrame) == .initialized(totalHeight: 400))
    for step in [250, 500, 750] {
        let f = try #require(document.cropping(to: CGRect(x: 0, y: step, width: 320, height: 400)))
        let outcome = limited.append(frame: f)
        if step == 750 {
            #expect(outcome == .reachedLimit(totalHeight: 1000))
        }
    }
    #expect(limited.totalHeightPixels == 1000)
}

@Test func scrollStitcherHandlesLocalHoverChangeUpwardScrollAndPixelAlignment() throws {
    let document = try makePatternedTallImage(width: 320, height: 1200)
    let stitcher = ScrollStitcher(maxHeightPixels: 5000)
    let frameH = 360

    let frame0 = try #require(document.cropping(to: CGRect(x: 0, y: 120, width: 320, height: frameH)))
    #expect(stitcher.append(frame: frame0) == .initialized(totalHeight: frameH))

    // Simulate a local hover highlight (e.g., button highlight / blinking widget) without scrolling.
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let hoverCtx = try #require(CGContext(
        data: nil,
        width: 320,
        height: frameH,
        bitsPerComponent: 8,
        bytesPerRow: 320 * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    hoverCtx.draw(frame0, in: CGRect(x: 0, y: 0, width: 320, height: frameH))
    hoverCtx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
    hoverCtx.fill(CGRect(x: 40, y: 140, width: 120, height: 32))
    let hoveredFrame = try #require(hoverCtx.makeImage())
    #expect(stitcher.append(frame: hoveredFrame) == .unchanged)
    #expect(stitcher.totalHeightPixels == frameH)

    // Scroll down normally.
    let frameDown = try #require(document.cropping(to: CGRect(x: 0, y: 210, width: 320, height: frameH)))
    #expect(stitcher.append(frame: frameDown) == .appended(deltaY: 90, totalHeight: frameH + 90))

    // Scroll back up slightly: should report .scrolledUp, not .overlapLost, and keep stitched height intact.
    let frameUp = try #require(document.cropping(to: CGRect(x: 0, y: 150, width: 320, height: frameH)))
    #expect(stitcher.append(frame: frameUp) == .scrolledUp)
    #expect(stitcher.totalHeightPixels == frameH + 90)

    // Continue scrolling down past the previous watermark: stitches cleanly.
    let frameDownMore = try #require(document.cropping(to: CGRect(x: 0, y: 290, width: 320, height: frameH)))
    #expect(stitcher.append(frame: frameDownMore) == .appended(deltaY: 80, totalHeight: frameH + 170))

    // Repeating-card layout: scrolling up must report .scrolledUp rather than aliasing onto the next card down.
    let cardListCtx = try #require(CGContext(
        data: nil,
        width: 320,
        height: 1200,
        bitsPerComponent: 8,
        bytesPerRow: 320 * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    cardListCtx.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))
    cardListCtx.fill(CGRect(x: 0, y: 0, width: 320, height: 1200))
    for i in 0..<10 {
        let y = CGFloat(i * 120)
        cardListCtx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        cardListCtx.fill(CGRect(x: 12, y: y + 8, width: 296, height: 104))
        // Small unique colored badge per card (most of the card is identical white layout).
        cardListCtx.setFillColor(CGColor(
            srgbRed: CGFloat((i * 53) % 255) / 255,
            green: CGFloat((i * 97) % 255) / 255,
            blue: CGFloat((i * 151) % 255) / 255,
            alpha: 1
        ))
        cardListCtx.fill(CGRect(x: 24 + CGFloat(i % 4) * 18, y: y + 24, width: 36, height: 36))
    }
    let repeatingCards = try #require(cardListCtx.makeImage())
    let cardStitcher = ScrollStitcher(maxHeightPixels: 5000)
    let c0 = try #require(repeatingCards.cropping(to: CGRect(x: 0, y: 240, width: 320, height: 360)))
    let cDown = try #require(repeatingCards.cropping(to: CGRect(x: 0, y: 300, width: 320, height: 360)))
    let cUp = try #require(repeatingCards.cropping(to: CGRect(x: 0, y: 260, width: 320, height: 360)))
    #expect(cardStitcher.append(frame: c0) == .initialized(totalHeight: 360))
    #expect(cardStitcher.append(frame: cDown) == .appended(deltaY: 60, totalHeight: 420))
    #expect(cardStitcher.append(frame: cUp) == .scrolledUp)
    #expect(cardStitcher.totalHeightPixels == 420)

    // Verify fractional selection rect aligns identically between pixelCropRect and SCStream parameters.
    let screenSize = CGSize(width: 1512, height: 982)
    let geometry = CaptureGeometry(screen: CGRect(origin: .zero, size: screenSize))
    let fractionalLocal = CGRect(x: 100.3, y: 120.7, width: 400.4, height: 300.6)
    let cropRect = try #require(geometry.pixelCropRect(for: fractionalLocal, imageWidth: 3024, imageHeight: 1964))
    let streamParams = try #require(ScrollingCaptureController.alignedStreamCaptureParameters(
        localSourceRect: fractionalLocal,
        contentSize: screenSize,
        pointPixelScale: 2.0
    ))
    #expect(streamParams.width == Int(cropRect.width))
    #expect(streamParams.height == Int(cropRect.height))
    #expect(Int((streamParams.sourceRect.width * 2.0).rounded()) == streamParams.width)
    #expect(Int((streamParams.sourceRect.height * 2.0).rounded()) == streamParams.height)
}

@MainActor @Test func pinnedImageSupportsZoomOpacityAndRightClickDelete() async throws {
    _ = NSApplication.shared
    let lifecycle = LifecycleCoordinator(enabled: [.screenCapture])
    let coordinator = ScreenCaptureCoordinator(lifecycle: lifecycle) { ScreenCapturePreferencesRecord() }
    defer { coordinator.stop() }

    let img = try makeSolidImage(width: 400, height: 300, r: 40, g: 120, b: 220)
    let pin1 = coordinator.pinImage(img, at: CGRect(x: 100, y: 100, width: 200, height: 150), scaleFactor: 2)
    let pin2 = coordinator.pinImage(img, at: CGRect(x: 340, y: 100, width: 200, height: 150), scaleFactor: 2)
    #expect(coordinator.pinnedPanels.count == 2)
    #expect(pin1.level == .floating)

    // Zoom & opacity bounds.
    pin1.setScale(1.5, showHUD: false)
    #expect(pin1.frame.size == CGSize(width: 300, height: 225))
    pin1.setScale(9.0, showHUD: false)
    #expect(pin1.currentScale == 4.0)
    pin1.setOpacity(0.6, showHUD: false)
    #expect(abs(pin1.alphaValue - 0.6) < 0.01)

    // Right-click menu exposes 删除贴图 and 删除全部贴图 when multiple pins exist.
    let menu = pin1.buildContextMenu()
    let titles = menu.items.map(\.title)
    #expect(titles.contains("复制图片"))
    #expect(titles.contains("保存图片"))
    #expect(titles.contains("删除贴图"))
    #expect(titles.contains("删除全部贴图"))

    // Triggering 删除贴图 menu action removes pin1 cleanly.
    let deleteItem = try #require(menu.items.first(where: { $0.title == "删除贴图" }))
    let deleteAction = try #require(deleteItem.action)
    _ = (deleteItem.target as? NSObject)?.perform(deleteAction, with: deleteItem)
    #expect(coordinator.pinnedPanels.count == 1)
    #expect(coordinator.pinnedPanels.first === pin2)

    // Single remaining pin hides 删除全部贴图 and dismissAllPins clears all.
    #expect(!pin2.buildContextMenu().items.map(\.title).contains("删除全部贴图"))
    coordinator.dismissAllPins()
    #expect(coordinator.pinnedPanels.isEmpty)
}
