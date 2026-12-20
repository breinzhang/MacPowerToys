import SwiftUI

public enum DictationCapsuleGeometry {
    static let shadowMargin: CGFloat = 10

    public static func frame(visibleFrame v: CGRect, screenFrame: CGRect) -> CGRect {
        let width = min(96, v.width), height = min(22, v.height)
        let inset: CGFloat = v.minY - screenFrame.minY <= 1 ? 24 : 10
        return CGRect(x: max(v.minX, min(v.midX - width / 2, v.maxX - width)),
                      y: max(v.minY, min(v.minY + inset, v.maxY - height)), width: width, height: height)
    }
}

@MainActor final class DictationCapsule: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private let wave = Wave()
    private var last = ContinuousClock.now

    init(screen: NSScreen) {
        let margin = DictationCapsuleGeometry.shadowMargin
        let content = DictationCapsuleGeometry.frame(visibleFrame: screen.visibleFrame, screenFrame: screen.frame)
        let rect = content.insetBy(dx: -margin, dy: -margin)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        contentView = NSHostingView(rootView: VoiceWaveCapsule(wave: wave).padding(margin))
        setFrame(rect, display: false)
    }

    func update(_ rms: Double) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard last.duration(to: .now) >= .milliseconds(reduced ? 160 : 40) else { return }
        last = .now
        let level = 3 + min(10.5, sqrt(rms) * 26)
        let previous = wave.levels.last ?? 3
        wave.levels = Array(wave.levels.dropFirst()) + [previous + (level - previous) * (reduced ? 0.28 : 0.75)]
    }
}

@Observable @MainActor private final class Wave {
    var levels = Array(repeating: CGFloat(3), count: 11)
}

private struct VoiceWaveCapsule: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let wave: Wave
    private var levels: [CGFloat] { wave.levels }

    private var highContrastFallback: Bool {
        reduceTransparency || contrast == .increased
    }

    var body: some View {
        let bars = HStack(spacing: 3.2) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 1.0, green: 0.76, blue: 0.20),
                                Color(red: 1.0, green: 0.45, blue: 0.16),
                                Color(red: 0.93, green: 0.24, blue: 0.22)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 2.4, height: max(3.0, min(13.5, levels[i])))
            }
        }
        .frame(width: 96, height: 22)

        if highContrastFallback {
            bars
                .background(Color(nsColor: .windowBackgroundColor), in: .capsule)
                .overlay(Capsule().strokeBorder(Color(nsColor: .labelColor), lineWidth: 1.0))
                .shadow(color: Color.black.opacity(0.18), radius: 4, y: 2)
        } else {
            bars
                .glassEffect(.regular, in: .capsule)
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(scheme == .dark ? 0.26 : 0.58), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 5, y: 2)
        }
    }
}
