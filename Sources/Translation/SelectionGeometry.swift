import Foundation

struct SelectionGeometry {
    let screen: CGRect
    enum Handle: CaseIterable { case bottomLeft, bottom, bottomRight, left, move, right, topLeft, top, topRight }

    static func appKit(_ bounds: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
    }

    func pixels(_ rect: CGRect, width: Int, height: Int) -> CGRect? {
        let r = screen.intersection(rect)
        guard r.width >= 8, r.height >= 8, !r.isNull else { return nil }
        let sx = CGFloat(width) / screen.width
        let sy = CGFloat(height) / screen.height
        let result = CGRect(
            x: (r.minX - screen.minX) * sx, y: (screen.maxY - r.maxY) * sy, width: r.width * sx,
            height: r.height * sy
        ).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return result.isEmpty ? nil : result
    }

    func selection(_ a: CGPoint, _ b: CGPoint) -> CGRect? {
        clamped(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
    }

    func clamped(_ rect: CGRect) -> CGRect? {
        let r = rect.standardized.intersection(screen)
        guard !r.isEmpty, screen.width >= 8, screen.height >= 8 else { return nil }
        return fit(r.origin, CGSize(width: max(8, r.width), height: max(8, r.height)))
    }

    func hit(_ point: CGPoint, in r: CGRect) -> Handle? {
        guard r.insetBy(dx: -5, dy: -5).contains(point) else { return nil }
        func index(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int {
            let margin = min(5, (high - low) / 3)
            return value <= low + margin ? 0 : value >= high - margin ? 2 : 1
        }
        return Handle.allCases[index(point.y, r.minY, r.maxY) * 3 + index(point.x, r.minX, r.maxX)]
    }

    func adjust(_ r: CGRect, _ handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        if handle == .move { return fit(CGPoint(x: r.minX + dx, y: r.minY + dy), r.size) }
        var l = r.minX
        var b = r.minY
        var t = r.maxY
        var h = r.maxX
        if [.left, .bottomLeft, .topLeft].contains(handle) { l = max(screen.minX, min(h - 8, l + dx)) }
        if [.right, .bottomRight, .topRight].contains(handle) { h = min(screen.maxX, max(l + 8, h + dx)) }
        if [.bottom, .bottomLeft, .bottomRight].contains(handle) { b = max(screen.minY, min(t - 8, b + dy)) }
        if [.top, .topLeft, .topRight].contains(handle) { t = min(screen.maxY, max(b + 8, t + dy)) }
        return fit(CGPoint(x: l, y: b), CGSize(width: max(8, h - l), height: max(8, t - b)))
    }

    func key(_ code: UInt16, shift: Bool, in r: CGRect) -> CGRect? {
        guard (123...126).contains(code) else { return nil }
        return adjust(
            r, shift ? .topRight : .move, dx: code == 123 ? -1 : code == 124 ? 1 : 0,
            dy: code == 125 ? -1 : code == 126 ? 1 : 0)
    }

    private func fit(_ p: CGPoint, _ size: CGSize) -> CGRect {
        func origin(_ value: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            let limit = high - length
            // 跨零坐标时，减去长度再加回可能向上舍入到屏幕外。
            let upper = limit + length > high ? limit.nextDown : limit
            return max(low, min(value, upper))
        }
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        return CGRect(
            x: origin(p.x, width, screen.minX, screen.maxX),
            y: origin(p.y, height, screen.minY, screen.maxY), width: width, height: height)
    }

    func panel(_ r: CGRect, size: CGSize) -> CGRect {
        let x = r.maxX + size.width > screen.maxX ? r.maxX - size.width : r.maxX
        let below = fit(CGPoint(x: x, y: r.minY - size.height - 8), size)
        for p in [
            below.origin, CGPoint(x: x, y: r.maxY + 8), CGPoint(x: r.maxX + 8, y: r.midY - size.height / 2),
            CGPoint(x: r.minX - size.width - 8, y: r.midY - size.height / 2),
        ] {
            let frame = fit(p, size)
            if !frame.intersects(r) { return frame }
        }
        return below
    }

    func resizedPanel(_ initial: CGRect, dx: CGFloat, dy: CGFloat, minSize: CGSize) -> CGRect {
        let minWidth = min(minSize.width, screen.width)
        let minHeight = min(minSize.height, screen.height)
        let maxWidth = max(minWidth, min(screen.width, screen.maxX - initial.minX))
        let maxHeight = max(minHeight, min(screen.height, initial.maxY - screen.minY))
        var width = min(maxWidth, max(minWidth, initial.width + dx))
        // 跨零坐标时，左上角加上宽度可能向上舍入到屏幕外。
        while initial.minX + width > screen.maxX && width > minWidth { width = width.nextDown }
        var height = min(maxHeight, max(minHeight, initial.height - dy))
        var y = initial.maxY - height
        if y < screen.minY {
            y = screen.minY
            height = max(minHeight, initial.maxY - y)
        }
        return CGRect(x: initial.minX, y: y, width: width, height: height)
    }
}
