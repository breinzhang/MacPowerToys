import CoreGraphics
import Foundation

public struct WindowCandidate: Equatable, Sendable {
    public let windowID: CGWindowID
    public let frame: CGRect
    public let ownerName: String
    public let title: String

    public init(windowID: CGWindowID, frame: CGRect, ownerName: String = "", title: String = "") {
        self.windowID = windowID
        self.frame = frame
        self.ownerName = ownerName
        self.title = title
    }
}

public struct CaptureGeometry: Sendable, Equatable {
    public let screen: CGRect
    public let minimumSize: CGFloat

    public enum Handle: CaseIterable, Sendable {
        case topLeft, top, topRight
        case left, move, right
        case bottomLeft, bottom, bottomRight
    }

    public init(screen: CGRect, minimumSize: CGFloat = 12) {
        self.screen = screen
        self.minimumSize = minimumSize
    }

    public static func cgRectToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.minX,
            y: primaryScreenHeight - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    public static func appKitRectToCG(_ appKitRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: appKitRect.minX,
            y: primaryScreenHeight - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    // Converts a screen-space AppKit rect to display-local top-left (flipped) points.
    public func toFlippedLocal(_ appKitRect: CGRect) -> CGRect {
        CGRect(
            x: appKitRect.minX - screen.minX,
            y: screen.maxY - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    // Converts a display-local top-left (flipped) rect back to AppKit global screen coordinates.
    public func toAppKitGlobal(_ flippedLocal: CGRect) -> CGRect {
        CGRect(
            x: screen.minX + flippedLocal.minX,
            y: screen.maxY - flippedLocal.maxY,
            width: flippedLocal.width,
            height: flippedLocal.height
        )
    }

    public func pixelCropRect(for flippedLocal: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect? {
        let localBounds = CGRect(origin: .zero, size: screen.size)
        let clipped = flippedLocal.standardized.intersection(localBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1, screen.width > 0, screen.height > 0 else {
            return nil
        }
        let scaleX = CGFloat(imageWidth) / screen.width
        let scaleY = CGFloat(imageHeight) / screen.height
        let raw = CGRect(
            x: clipped.minX * scaleX,
            y: clipped.minY * scaleY,
            width: clipped.width * scaleX,
            height: clipped.height * scaleY
        ).integral
        let imageBounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let result = raw.intersection(imageBounds)
        return result.isEmpty ? nil : result
    }

    public func selection(from a: CGPoint, to b: CGPoint) -> CGRect? {
        let raw = CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
        return clampedLocal(raw)
    }

    public func clampedLocal(_ rect: CGRect) -> CGRect? {
        let bounds = CGRect(origin: .zero, size: screen.size)
        let clipped = rect.standardized.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty, bounds.width >= minimumSize, bounds.height >= minimumSize else {
            return nil
        }
        return fitLocal(
            origin: clipped.origin,
            size: CGSize(width: max(minimumSize, clipped.width), height: max(minimumSize, clipped.height))
        )
    }

    public func hitTest(_ point: CGPoint, in rect: CGRect, margin: CGFloat = 6) -> Handle? {
        guard rect.insetBy(dx: -margin, dy: -margin).contains(point) else { return nil }
        func index(_ value: CGFloat, low: CGFloat, high: CGFloat) -> Int {
            let edge = min(margin, (high - low) / 3)
            if value <= low + edge { return 0 }
            if value >= high - edge { return 2 }
            return 1
        }
        let row = index(point.y, low: rect.minY, high: rect.maxY)
        let col = index(point.x, low: rect.minX, high: rect.maxX)
        return Handle.allCases[row * 3 + col]
    }

    public func adjust(_ rect: CGRect, handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        if handle == .move {
            return fitLocal(origin: CGPoint(x: rect.minX + dx, y: rect.minY + dy), size: rect.size)
        }
        var left = rect.minX
        var top = rect.minY
        var right = rect.maxX
        var bottom = rect.maxY
        if [.left, .topLeft, .bottomLeft].contains(handle) {
            left = max(0, min(right - minimumSize, left + dx))
        }
        if [.right, .topRight, .bottomRight].contains(handle) {
            right = min(screen.width, max(left + minimumSize, right + dx))
        }
        if [.top, .topLeft, .topRight].contains(handle) {
            top = max(0, min(bottom - minimumSize, top + dy))
        }
        if [.bottom, .bottomLeft, .bottomRight].contains(handle) {
            bottom = min(screen.height, max(top + minimumSize, bottom + dy))
        }
        return fitLocal(
            origin: CGPoint(x: left, y: top),
            size: CGSize(width: max(minimumSize, right - left), height: max(minimumSize, bottom - top))
        )
    }

    public func nudge(_ rect: CGRect, keyCode: UInt16, shift: Bool) -> CGRect? {
        let step: CGFloat = shift ? 10 : 1
        switch keyCode {
        case 123: return adjust(rect, handle: .move, dx: -step, dy: 0)
        case 124: return adjust(rect, handle: .move, dx: step, dy: 0)
        case 125: return adjust(rect, handle: .move, dx: 0, dy: step)
        case 126: return adjust(rect, handle: .move, dx: 0, dy: -step)
        default: return nil
        }
    }

    public func windowAt(_ flippedLocalPoint: CGPoint, candidates: [WindowCandidate]) -> CGRect? {
        let localBounds = CGRect(origin: .zero, size: screen.size)
        for candidate in candidates {
            let localFrame = toFlippedLocal(candidate.frame).intersection(localBounds)
            guard !localFrame.isNull, localFrame.width >= minimumSize, localFrame.height >= minimumSize else {
                continue
            }
            if localFrame.contains(flippedLocalPoint) {
                return localFrame
            }
        }
        return nil
    }

    public func floatingToolbarFrame(around appKitRect: CGRect, size: CGSize, visibleScreen: CGRect) -> CGRect {
        let margin: CGFloat = 8
        let preferredX = max(visibleScreen.minX + margin, min(appKitRect.maxX - size.width, visibleScreen.maxX - size.width - margin))
        let belowY = appKitRect.minY - size.height - margin
        if belowY >= visibleScreen.minY + margin {
            return CGRect(x: preferredX, y: belowY, width: size.width, height: size.height)
        }
        let aboveY = appKitRect.maxY + margin
        if aboveY + size.height <= visibleScreen.maxY - margin {
            return CGRect(x: preferredX, y: aboveY, width: size.width, height: size.height)
        }
        let insideY = max(visibleScreen.minY + margin, min(appKitRect.minY + margin, visibleScreen.maxY - size.height - margin))
        return CGRect(x: preferredX, y: insideY, width: size.width, height: size.height)
    }

    public func sidePreviewFrame(beside appKitRect: CGRect, size: CGSize, visibleScreen: CGRect) -> CGRect {
        let margin: CGFloat = 12
        let clampedHeight = min(size.height, visibleScreen.height - margin * 2)
        let clampedWidth = min(size.width, visibleScreen.width - margin * 2)
        let centeredY = max(
            visibleScreen.minY + margin,
            min(appKitRect.midY - clampedHeight / 2, visibleScreen.maxY - clampedHeight - margin)
        )
        let rightX = appKitRect.maxX + margin
        if rightX + clampedWidth <= visibleScreen.maxX - margin {
            return CGRect(x: rightX, y: centeredY, width: clampedWidth, height: clampedHeight)
        }
        let leftX = appKitRect.minX - clampedWidth - margin
        if leftX >= visibleScreen.minX + margin {
            return CGRect(x: leftX, y: centeredY, width: clampedWidth, height: clampedHeight)
        }
        let fallbackX = max(visibleScreen.minX + margin, visibleScreen.maxX - clampedWidth - margin)
        return CGRect(x: fallbackX, y: centeredY, width: clampedWidth, height: clampedHeight)
    }

    private func fitLocal(origin: CGPoint, size: CGSize) -> CGRect {
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        let maxX = max(0, screen.width - width)
        let maxY = max(0, screen.height - height)
        return CGRect(
            x: max(0, min(origin.x, maxX)),
            y: max(0, min(origin.y, maxY)),
            width: width,
            height: height
        )
    }
}
