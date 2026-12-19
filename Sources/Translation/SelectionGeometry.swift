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
        let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized.intersection(screen)
        guard !r.isEmpty else { return nil }
        return fit(CGPoint(x: r.minX, y: r.minY), CGSize(width: max(8, r.width), height: max(8, r.height)))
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
        return CGRect(x: l, y: b, width: h - l, height: t - b)
    }

    func key(_ code: UInt16, shift: Bool, in r: CGRect) -> CGRect? {
        guard (123...126).contains(code) else { return nil }
        return adjust(
            r, shift ? .topRight : .move, dx: code == 123 ? -1 : code == 124 ? 1 : 0,
            dy: code == 125 ? -1 : code == 126 ? 1 : 0)
    }

    private func fit(_ p: CGPoint, _ size: CGSize) -> CGRect {
        CGRect(
            x: max(screen.minX, min(p.x, screen.maxX - size.width)),
            y: max(screen.minY, min(p.y, screen.maxY - size.height)), width: size.width, height: size.height)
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
}
