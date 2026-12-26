import AppKit
import CoreGraphics
import CoreImage
import Foundation

public enum AnnotationTool: String, CaseIterable, Sendable {
    case rectangle
    case arrow
    case brush
    case mosaic
    case text
}

public enum MosaicEffect: String, CaseIterable, Sendable {
    case pixelate
    case blur

    public var title: String {
        switch self {
        case .pixelate: "像素"
        case .blur: "模糊"
        }
    }
}

public enum MosaicShape: String, CaseIterable, Sendable {
    case brush
    case rectangle

    public var title: String {
        switch self {
        case .brush: "涂抹"
        case .rectangle: "矩形"
        }
    }
}

public enum AnnotationStrokePreset: Int, CaseIterable, Sendable {
    case thin = 0
    case medium = 1
    case thick = 2

    public var strokeWidth: CGFloat {
        switch self {
        case .thin: 2
        case .medium: 4
        case .thick: 7
        }
    }

    public var mosaicBrushWidth: CGFloat {
        switch self {
        case .thin: 14
        case .medium: 24
        case .thick: 38
        }
    }

    public var fontSize: CGFloat {
        switch self {
        case .thin: 16
        case .medium: 22
        case .thick: 30
        }
    }
}

public struct AnnotationColor: Equatable, Sendable, Hashable {
    public let red: CGFloat
    public let green: CGFloat
    public let blue: CGFloat
    public let alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let red = AnnotationColor(red: 0.95, green: 0.24, blue: 0.22)
    public static let orange = AnnotationColor(red: 0.98, green: 0.62, blue: 0.14)
    public static let yellow = AnnotationColor(red: 0.96, green: 0.84, blue: 0.16)
    public static let green = AnnotationColor(red: 0.18, green: 0.76, blue: 0.36)
    public static let blue = AnnotationColor(red: 0.14, green: 0.52, blue: 0.98)
    public static let white = AnnotationColor(red: 1.0, green: 1.0, blue: 1.0)
    public static let black = AnnotationColor(red: 0.10, green: 0.10, blue: 0.12)

    public static let presets: [AnnotationColor] = [.red, .orange, .yellow, .green, .blue, .white, .black]

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

public struct AnnotationItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case rectangle(CGRect)
        case arrow(start: CGPoint, end: CGPoint)
        case brush([CGPoint])
        case mosaicRect(CGRect, effect: MosaicEffect)
        case mosaicBrush([CGPoint], effect: MosaicEffect)
        case text(origin: CGPoint, content: String, fontSize: CGFloat)
    }

    public let id: UUID
    public var kind: Kind
    public var color: AnnotationColor
    public var lineWidth: CGFloat

    public init(id: UUID = UUID(), kind: Kind, color: AnnotationColor, lineWidth: CGFloat) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
    }

    public var boundingBox: CGRect {
        switch kind {
        case .rectangle(let rect):
            return rect.standardized.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        case .arrow(let start, let end):
            let pad = max(12, lineWidth * 3.5)
            return CGRect(
                x: min(start.x, end.x) - pad,
                y: min(start.y, end.y) - pad,
                width: abs(end.x - start.x) + pad * 2,
                height: abs(end.y - start.y) + pad * 2
            )
        case .brush(let points), .mosaicBrush(let points, _):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let pad = lineWidth / 2 + 2
            return CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)
        case .mosaicRect(let rect, _):
            return rect.standardized
        case .text(let origin, let content, let fontSize):
            let size = Self.measureText(content, fontSize: fontSize)
            return CGRect(origin: origin, size: CGSize(width: max(24, size.width + 6), height: max(fontSize * 1.2, size.height + 4)))
        }
    }

    public func translated(dx: CGFloat, dy: CGFloat) -> AnnotationItem {
        var copy = self
        switch kind {
        case .rectangle(let rect):
            copy.kind = .rectangle(rect.offsetBy(dx: dx, dy: dy))
        case .arrow(let start, let end):
            copy.kind = .arrow(
                start: CGPoint(x: start.x + dx, y: start.y + dy),
                end: CGPoint(x: end.x + dx, y: end.y + dy)
            )
        case .brush(let points):
            copy.kind = .brush(points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
        case .mosaicRect(let rect, let effect):
            copy.kind = .mosaicRect(rect.offsetBy(dx: dx, dy: dy), effect: effect)
        case .mosaicBrush(let points, let effect):
            copy.kind = .mosaicBrush(points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, effect: effect)
        case .text(let origin, let content, let fontSize):
            copy.kind = .text(origin: CGPoint(x: origin.x + dx, y: origin.y + dy), content: content, fontSize: fontSize)
        }
        return copy
    }

    public func hitTest(_ point: CGPoint, tolerance: CGFloat = 8) -> Bool {
        switch kind {
        case .rectangle(let rect):
            let std = rect.standardized
            let outer = std.insetBy(dx: -(lineWidth / 2 + tolerance), dy: -(lineWidth / 2 + tolerance))
            let inner = std.insetBy(dx: lineWidth / 2 + tolerance, dy: lineWidth / 2 + tolerance)
            return outer.contains(point) && (inner.isNull || inner.isEmpty || !inner.contains(point))
        case .arrow(let start, let end):
            return Self.distanceToSegment(point, start, end) <= max(tolerance, lineWidth + 5)
        case .brush(let points), .mosaicBrush(let points, _):
            guard !points.isEmpty else { return false }
            let threshold = max(tolerance, lineWidth / 2 + 5)
            if points.count == 1 {
                return hypot(point.x - points[0].x, point.y - points[0].y) <= threshold
            }
            for i in 0..<(points.count - 1) {
                if Self.distanceToSegment(point, points[i], points[i + 1]) <= threshold {
                    return true
                }
            }
            return false
        case .mosaicRect(let rect, _):
            return rect.standardized.insetBy(dx: -4, dy: -4).contains(point)
        case .text:
            return boundingBox.insetBy(dx: -4, dy: -4).contains(point)
        }
    }

    static func measureText(_ content: String, fontSize: CGFloat) -> CGSize {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attributed = NSAttributedString(string: content.isEmpty ? " " : content, attributes: [.font: font])
        let rect = attributed.boundingRect(
            with: CGSize(width: 2000, height: 2000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    private static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSq = dx * dx + dy * dy
        guard lengthSq > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

public struct AnnotationDocument: Equatable, Sendable {
    public private(set) var items: [AnnotationItem] = []
    public var selectedID: UUID?
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public mutating func append(_ item: AnnotationItem) {
        pushUndo()
        items.append(item)
        selectedID = item.id
    }

    public mutating func beginMoveMutation() {
        pushUndo()
    }

    public mutating func replaceItem(_ updated: AnnotationItem) {
        guard let idx = items.firstIndex(where: { $0.id == updated.id }) else { return }
        items[idx] = updated
    }

    @discardableResult
    public mutating func deleteSelected() -> Bool {
        guard let selectedID, let idx = items.firstIndex(where: { $0.id == selectedID }) else { return false }
        pushUndo()
        items.remove(at: idx)
        self.selectedID = nil
        return true
    }

    public func hitTest(_ point: CGPoint) -> AnnotationItem? {
        for item in items.reversed() where item.hitTest(point) {
            return item
        }
        return nil
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = previous
        if let selectedID, !items.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        if let selectedID, !items.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
        return true
    }

    public mutating func reset() {
        items.removeAll()
        selectedID = nil
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func pushUndo() {
        undoStack.append(items)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
}

public enum AnnotationRenderer {
    // Shared CIContext is thread-safe per Apple documentation.
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func renderFinalImage(
        baseImage: CGImage,
        logicalSize: CGSize,
        items: [AnnotationItem]
    ) -> CGImage? {
        let width = baseImage.width
        let height = baseImage.height
        guard width > 0, height > 0, logicalSize.width > 0, logicalSize.height > 0 else { return nil }
        let colorSpace = baseImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        context.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Flip to top-left logical coordinates matching AnnotationItem geometry.
        let scaleX = CGFloat(width) / logicalSize.width
        let scaleY = CGFloat(height) / logicalSize.height
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scaleX, y: -scaleY)
        drawItems(items, baseImage: baseImage, logicalSize: logicalSize, in: context, selectedID: nil)
        context.restoreGState()
        return context.makeImage()
    }

    // Draws annotations in a flipped (top-left origin) CGContext whose coordinates match logicalSize.
    public static func drawItems(
        _ items: [AnnotationItem],
        baseImage: CGImage?,
        logicalSize: CGSize,
        in context: CGContext,
        selectedID: UUID?
    ) {
        for item in items {
            drawItem(item, baseImage: baseImage, logicalSize: logicalSize, in: context)
            if item.id == selectedID {
                drawSelectionHighlight(for: item, in: context)
            }
        }
    }

    public static func drawItem(
        _ item: AnnotationItem,
        baseImage: CGImage?,
        logicalSize: CGSize,
        in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        switch item.kind {
        case .rectangle(let rect):
            let std = rect.standardized
            context.setStrokeColor(item.color.cgColor)
            context.setLineWidth(item.lineWidth)
            context.setLineJoin(.round)
            context.stroke(std)

        case .arrow(let start, let end):
            drawArrow(from: start, to: end, color: item.color.cgColor, lineWidth: item.lineWidth, in: context)

        case .brush(let points):
            guard !points.isEmpty else { return }
            context.setStrokeColor(item.color.cgColor)
            context.setLineWidth(item.lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            if points.count == 1 {
                let r = item.lineWidth / 2
                context.setFillColor(item.color.cgColor)
                context.fillEllipse(in: CGRect(x: points[0].x - r, y: points[0].y - r, width: r * 2, height: r * 2))
            } else {
                context.beginPath()
                context.move(to: points[0])
                for p in points.dropFirst() { context.addLine(to: p) }
                context.strokePath()
            }

        case .mosaicRect(let rect, let effect):
            guard let baseImage else { return }
            let std = rect.standardized
            guard !std.isEmpty else { return }
            drawMosaicPatch(
                clipPath: CGPath(rect: std, transform: nil),
                bounds: std,
                effect: effect,
                baseImage: baseImage,
                logicalSize: logicalSize,
                in: context
            )

        case .mosaicBrush(let points, let effect):
            guard let baseImage, !points.isEmpty else { return }
            let path = CGMutablePath()
            if points.count == 1 {
                let r = item.lineWidth / 2
                path.addEllipse(in: CGRect(x: points[0].x - r, y: points[0].y - r, width: r * 2, height: r * 2))
                drawMosaicPatch(
                    clipPath: path,
                    bounds: path.boundingBoxOfPath,
                    effect: effect,
                    baseImage: baseImage,
                    logicalSize: logicalSize,
                    in: context
                )
            } else {
                path.move(to: points[0])
                for p in points.dropFirst() { path.addLine(to: p) }
                let stroked = path.copy(
                    strokingWithWidth: item.lineWidth,
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 4
                )
                drawMosaicPatch(
                    clipPath: stroked,
                    bounds: stroked.boundingBoxOfPath,
                    effect: effect,
                    baseImage: baseImage,
                    logicalSize: logicalSize,
                    in: context
                )
            }

        case .text(let origin, let content, let fontSize):
            guard !content.isEmpty else { return }
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: item.color.nsColor,
                .shadow: shadow
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            (content as NSString).draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: CGColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }
        let angle = atan2(dy, dx)
        let headLength = min(length * 0.45, max(14, lineWidth * 4.2))
        let headWidth = headLength * 0.72
        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.65),
            y: end.y - sin(angle) * (headLength * 0.65)
        )

        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.beginPath()
        context.move(to: start)
        context.addLine(to: shaftEnd)
        context.strokePath()

        let leftWing = CGPoint(
            x: end.x - cos(angle) * headLength + sin(angle) * (headWidth / 2),
            y: end.y - sin(angle) * headLength - cos(angle) * (headWidth / 2)
        )
        let rightWing = CGPoint(
            x: end.x - cos(angle) * headLength - sin(angle) * (headWidth / 2),
            y: end.y - sin(angle) * headLength + cos(angle) * (headWidth / 2)
        )
        context.beginPath()
        context.move(to: end)
        context.addLine(to: leftWing)
        context.addLine(to: rightWing)
        context.closePath()
        context.fillPath()
    }

    private static func drawMosaicPatch(
        clipPath: CGPath,
        bounds: CGRect,
        effect: MosaicEffect,
        baseImage: CGImage,
        logicalSize: CGSize,
        in context: CGContext
    ) {
        guard logicalSize.width > 0, logicalSize.height > 0 else { return }
        let scaleX = CGFloat(baseImage.width) / logicalSize.width
        let scaleY = CGFloat(baseImage.height) / logicalSize.height
        let imageLogicalBounds = CGRect(origin: .zero, size: logicalSize)
        let visibleLogical = bounds.intersection(imageLogicalBounds)
        guard !visibleLogical.isNull, !visibleLogical.isEmpty else { return }

        let padding: CGFloat = effect == .blur ? 24 : 16
        let expandedLogical = visibleLogical.insetBy(dx: -padding, dy: -padding).intersection(imageLogicalBounds)
        let pixelCrop = CGRect(
            x: floor(expandedLogical.minX * scaleX),
            y: floor(expandedLogical.minY * scaleY),
            width: ceil(expandedLogical.width * scaleX),
            height: ceil(expandedLogical.height * scaleY)
        ).intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))
        guard !pixelCrop.isEmpty, let patch = baseImage.cropping(to: pixelCrop) else { return }

        let ciInput = CIImage(cgImage: patch)
        let filtered: CIImage?
        switch effect {
        case .pixelate:
            let blockSize = max(10, 12 * scaleX)
            let filter = CIFilter(name: "CIPixellate")
            filter?.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(blockSize, forKey: kCIInputScaleKey)
            filter?.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
            filtered = filter?.outputImage?.cropped(to: ciInput.extent)
        case .blur:
            let radius = max(10, 10 * scaleX)
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(radius, forKey: kCIInputRadiusKey)
            filtered = filter?.outputImage?.cropped(to: ciInput.extent)
        }
        guard let output = filtered, let renderedPatch = ciContext.createCGImage(output, from: ciInput.extent) else {
            return
        }

        let drawRect = CGRect(
            x: pixelCrop.minX / scaleX,
            y: pixelCrop.minY / scaleY,
            width: pixelCrop.width / scaleX,
            height: pixelCrop.height / scaleY
        )

        context.saveGState()
        context.addPath(clipPath)
        context.clip()
        // Context is flipped (top-left origin), so unflip locally when drawing the CGImage patch.
        context.translateBy(x: drawRect.minX, y: drawRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(renderedPatch, in: CGRect(origin: .zero, size: drawRect.size))
        context.restoreGState()
    }

    private static func drawSelectionHighlight(for item: AnnotationItem, in context: CGContext) {
        let box = item.boundingBox.insetBy(dx: -4, dy: -4)
        context.saveGState()
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [4, 3])
        context.stroke(box)
        context.restoreGState()
    }
}
