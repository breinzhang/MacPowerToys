import SwiftUI


public func octopusBodyPath() -> Path {
    Path { p in
        p.move(to: CGPoint(x: 128, y: 36))
        p.addCurve(to: CGPoint(x: 214, y: 124), control1: CGPoint(x: 184, y: 36), control2: CGPoint(x: 216, y: 74))
        p.addCurve(to: CGPoint(x: 204, y: 196), control1: CGPoint(x: 214, y: 154), control2: CGPoint(x: 226, y: 182))
        p.addCurve(to: CGPoint(x: 168, y: 184), control1: CGPoint(x: 188, y: 206), control2: CGPoint(x: 174, y: 198))
        p.addCurve(to: CGPoint(x: 158, y: 216), control1: CGPoint(x: 168, y: 202), control2: CGPoint(x: 170, y: 216))
        p.addCurve(to: CGPoint(x: 132, y: 192), control1: CGPoint(x: 144, y: 216), control2: CGPoint(x: 136, y: 204))
        p.addCurve(to: CGPoint(x: 108, y: 218), control1: CGPoint(x: 126, y: 206), control2: CGPoint(x: 122, y: 218))
        p.addCurve(to: CGPoint(x: 86, y: 186), control1: CGPoint(x: 92, y: 218), control2: CGPoint(x: 88, y: 202))
        p.addCurve(to: CGPoint(x: 50, y: 196), control1: CGPoint(x: 78, y: 198), control2: CGPoint(x: 64, y: 206))
        p.addCurve(to: CGPoint(x: 42, y: 124), control1: CGPoint(x: 32, y: 184), control2: CGPoint(x: 42, y: 154))
        p.addCurve(to: CGPoint(x: 128, y: 36), control1: CGPoint(x: 40, y: 74), control2: CGPoint(x: 72, y: 36))
        p.closeSubpath()
    }
}

public func octopusSmilePath() -> Path {
    Path { p in
        p.move(to: CGPoint(x: 114, y: 144))
        p.addCurve(to: CGPoint(x: 148, y: 144), control1: CGPoint(x: 120, y: 162), control2: CGPoint(x: 142, y: 162))
        p.addCurve(to: CGPoint(x: 114, y: 144), control1: CGPoint(x: 140, y: 147), control2: CGPoint(x: 122, y: 147))
        p.closeSubpath()
    }
}

public struct AppDockIcon: View {
    public let side: CGFloat

    public init(side: CGFloat) {
        self.side = side
    }

    private var meshColors: [Color] {
        [
            Color(red: 1.0, green: 0.88, blue: 0.32), Color(red: 1.0, green: 0.72, blue: 0.16), Color(red: 1.0, green: 0.52, blue: 0.12),
            Color(red: 1.0, green: 0.74, blue: 0.20), Color(red: 1.0, green: 0.54, blue: 0.14), Color(red: 0.96, green: 0.34, blue: 0.14),
            Color(red: 1.0, green: 0.56, blue: 0.18), Color(red: 0.94, green: 0.34, blue: 0.14), Color(red: 0.84, green: 0.18, blue: 0.14)
        ]
    }

    public var body: some View {
        let shape = octopusBodyPath()
        ZStack {
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    SIMD2(0.0, 0.0), SIMD2(0.5, 0.0), SIMD2(1.0, 0.0),
                    SIMD2(0.0, 0.5), SIMD2(0.5, 0.5), SIMD2(1.0, 0.5),
                    SIMD2(0.0, 1.0), SIMD2(0.5, 1.0), SIMD2(1.0, 1.0)
                ],
                colors: meshColors
            )
            .overlay(
                RoundedRectangle(cornerRadius: 58, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.55), Color.white.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 2.6
                    )
            )

            ZStack {
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 1.0, green: 0.995, blue: 0.97).opacity(0.96),
                                Color(red: 1.0, green: 0.97, blue: 0.95).opacity(0.84),
                                Color.white.opacity(0.58)
                            ],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        )
                    )
                    .shadow(color: Color(red: 0.50, green: 0.15, blue: 0.04).opacity(0.36), radius: 11, x: -3, y: 8)
                    .overlay(
                        shape.stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.95), Color.white.opacity(0.42)],
                                startPoint: .topTrailing,
                                endPoint: .bottomLeading
                            ),
                            lineWidth: 2.6
                        )
                    )

                feature(Path(ellipseIn: CGRect(x: 92, y: 102, width: 22, height: 28)))
                feature(Path(ellipseIn: CGRect(x: 146, y: 102, width: 22, height: 28)))
                feature(octopusSmilePath())
            }
            .rotationEffect(.degrees(-4))
        }
        .frame(width: 256, height: 256)
        .clipShape(RoundedRectangle(cornerRadius: 58, style: .continuous))
        .scaleEffect(side / 256)
        .frame(width: side, height: side)
    }

    @ViewBuilder
    private func feature(_ path: Path) -> some View {
        path
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.34, green: 0.12, blue: 0.06),
                        Color(red: 0.58, green: 0.22, blue: 0.10)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                path.stroke(Color.white.opacity(0.32), lineWidth: 1.2)
                    .offset(x: 0.8, y: 1.0)
                    .mask(path)
            )
    }
}

public struct MenuBarOctopusMark: View {
    public init() {}

    private var cutoutPath: Path {
        let leftEye = Path(ellipseIn: CGRect(x: 84, y: 98, width: 28, height: 34))
        let rightEye = Path(ellipseIn: CGRect(x: 144, y: 98, width: 28, height: 34))
        let smile = Path { p in
            p.move(to: CGPoint(x: 108, y: 146))
            p.addCurve(to: CGPoint(x: 152, y: 146), control1: CGPoint(x: 116, y: 168), control2: CGPoint(x: 144, y: 168))
            p.addCurve(to: CGPoint(x: 108, y: 146), control1: CGPoint(x: 142, y: 151), control2: CGPoint(x: 118, y: 151))
            p.closeSubpath()
        }
        return octopusBodyPath().subtracting(leftEye).subtracting(rightEye).subtracting(smile)
    }

    public var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            cutoutPath
                .fill(.primary)
                .frame(width: 256, height: 256)
                .rotationEffect(.degrees(-4))
                .scaleEffect((s * 1.12) / 256)
                .frame(width: g.size.width, height: g.size.height)
        }
    }
}

public struct TomatoMark: View {
    public var scale: CGFloat

    public init(scale: CGFloat = 1.0) {
        self.scale = scale
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.94, green: 0.25, blue: 0.20))
                .frame(width: 14 * scale, height: 14 * scale)
                .offset(y: 2 * scale)
            Capsule()
                .fill(Color(red: 0.24, green: 0.74, blue: 0.34))
                .frame(width: 7 * scale, height: 4 * scale)
                .rotationEffect(.degrees(-24))
                .offset(x: 2 * scale, y: -5.5 * scale)
        }
        .frame(width: 18 * scale, height: 19 * scale)
    }
}

@MainActor
enum BrandImages {
    static func dockArtwork(side: CGFloat) -> some View {
        AppDockIcon(side: side * 0.805).frame(width: side, height: side)
    }

    static let dock = render(dockArtwork(side: 512), template: false)
    static var mark: NSImage? { render(MenuBarOctopusMark().frame(width: 22, height: 22), template: true) }
    static let tomato = render(TomatoMark(), template: false)

    private static func render(_ content: some View, template: Bool) -> NSImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = template
        return image
    }
}
