import SwiftUI

extension Color {
  fileprivate init(neon rgb: Int) {
    self.init(
      red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
}

private struct MicroControl: View {
  let symbol, label: String
  let tint: Color
  let contrast: Bool
  let action: () -> Void
  @FocusState private var focused: Bool
  @State private var hovering = false

  var body: some View {
    let lit = hovering || focused
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 12, weight: .light))
        .foregroundStyle(lit ? tint : .white.opacity(contrast ? 0.92 : 0.56))
        .frame(width: 29, height: 23).contentShape(Rectangle())
        .overlay(Capsule().strokeBorder(lit ? tint : .clear, lineWidth: 1))
    }.buttonStyle(.plain).focused($focused).onHover { hovering = $0 }
      .help(label).accessibilityLabel(label)
  }
}

private struct SevenSegment: View {
  let time: String
  let tint: Color

  var body: some View {
    Canvas { context, size in
      let width = CGFloat(time.count - 1) * 56 + 20
      let scale = min(size.width / width, size.height / 84)
      context.translateBy(x: (size.width - width * scale) / 2, y: (size.height - 84 * scale) / 2)
      context.scaleBy(x: scale, y: scale)
      context.concatenate(.init(a: 1, b: 0, c: -0.095, d: 1, tx: 8, ty: 0))
      let masks = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]
      let bars: [(CGFloat, CGFloat, Bool)] = [
        (5, 5, false), (41, 5, true), (41, 41, true),
        (5, 77, false), (5, 41, true), (5, 5, true), (5, 41, false),
      ]
      var segment = Path()
      segment.addLines([
        CGPoint(x: 1, y: 0), .init(x: 5, y: -4), .init(x: 31, y: -4),
        .init(x: 35, y: 0), .init(x: 31, y: 4), .init(x: 5, y: 4),
      ])
      segment.closeSubpath()
      for character in time {
        guard let digit = character.wholeNumberValue else {
          for y in [24, 50] {
            context.fill(
              Path(roundedRect: CGRect(x: 3, y: y, width: 9, height: 9), cornerRadius: 1),
              with: .color(tint))
          }
          context.translateBy(x: 20, y: 0)
          continue
        }
        for (index, bar) in bars.enumerated() {
          let transform = CGAffineTransform(translationX: bar.0, y: bar.1).rotated(
            by: bar.2 ? .pi / 2 : 0)
          let on = masks[digit] & (1 << index) != 0
          context.fill(segment.applying(transform), with: .color(tint.opacity(on ? 1 : 0.065)))
        }
        context.translateBy(x: 56, y: 0)
      }
    }
  }
}

public struct PomodoroHUDView: View {
  let model: PomodoroModel
  @Environment(\.accessibilityReduceMotion) private var motion
  @Environment(\.accessibilityReduceTransparency) private var transparency
  @Environment(\.colorSchemeContrast) private var contrast
  public init(model: PomodoroModel) { self.model = model }

  public var body: some View {
    PomodoroDashboard(model: model, plain: motion || transparency || contrast == .increased)
  }
}

struct PomodoroDashboard: View {
  let model: PomodoroModel
  let plain: Bool
  @State private var reset: PomodoroCommandID?

  private var tint: Color {
    let s = model.display.snapshot
    if s.state == .paused { return Color(neon: 0xFFB800) }
    if s.phase != .focus { return Color(neon: 0x05FFA1) }
    return Color(neon: s.state == .ready ? 0x00F0FF : 0xFF2A6D)
  }

  private var shell: some View {
    ZStack {
      if plain {
        Color.black
      } else {
        LinearGradient(
          colors: [Color(neon: 0x070912), Color(neon: 0x0F1424)], startPoint: .topLeading,
          endPoint: .bottomTrailing)
      }
      Canvas { context, size in
        if !plain {
          for y in stride(from: 0, to: Int(size.height), by: 4) {
            context.fill(
              Path(CGRect(x: 0, y: CGFloat(y), width: size.width, height: 1)),
              with: .color(.white.opacity(0.025)))
          }
        }
        for x in [CGFloat(1), -1] {
          for y in [CGFloat(1), -1] {
            var corner = Path()
            corner.addLines([CGPoint(x: 10, y: 23), .init(x: 10, y: 10), .init(x: 23, y: 10)])
            let t = CGAffineTransform(
              a: x, b: 0, c: 0, d: y, tx: x < 0 ? size.width : 0, ty: y < 0 ? size.height : 0)
            context.stroke(corner.applying(t), with: .color(tint.opacity(0.7)), lineWidth: 1)
          }
        }
      }
    }.clipShape(RoundedRectangle(cornerRadius: 16))
  }

  private func bars(count: Int, lit: Int, width: CGFloat, height: CGFloat, spacing: CGFloat)
    -> some View
  {
    HStack(spacing: spacing) {
      ForEach(0..<count, id: \.self) { i in
        Rectangle().fill(tint.opacity(i < lit ? 1 : 0.17)).frame(width: width, height: height)
          .transformEffect(.init(a: 1, b: 0, c: -0.28, d: 1, tx: height * 0.14, ty: 0))
      }
    }.shadow(color: plain ? .clear : tint.opacity(0.55), radius: 4).accessibilityHidden(true)
  }

  public var body: some View {
    let d = model.display
    let s = d.snapshot
    let target = s.cycleTarget ?? d.preferences.longBreakInterval
    let action = s.state == .running ? "暂停" : (s.state == .paused ? "继续" : "开始")
    let status = s.state == .running ? "计时中" : (s.state == .paused ? "已暂停" : "待开始")
    let summary =
      "\(s.phase.title)，\(status)，\(d.time)，周期 \(s.completedInCycle)/\(target)，今日已完成 \(s.todayCompleted) 次，仅保留当天。\(d.message ?? "")"
    let allowed = d.canAct && reset == nil
    HStack {
      Image(
        systemName: s.phase == .focus
          ? "scope" : (s.phase == .longBreak ? "moon.stars" : "cup.and.saucer")
      )
      .foregroundStyle(tint).accessibilityHidden(true)
      bars(
        count: target, lit: s.completedInCycle, width: target > 6 ? 6 : 11, height: 9,
        spacing: target > 6 ? 3 : 5)
      if s.awaitingStartNotice { Circle().fill(tint).frame(width: 5, height: 5) }
      Spacer()
      if d.needsRetry {
        MicroControl(
          symbol: "externaldrive.badge.exclamationmark", label: "保存失败，重试", tint: tint,
          contrast: true
        ) {
          Task { await model.session.retry() }
        }
      } else if d.readOnly {
        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(summary)
      } else {
        Group {
          if s.state != .ready {
            MicroControl(symbol: "arrow.counterclockwise", label: "重置", tint: tint, contrast: plain)
            { reset = d.id }
          }
          MicroControl(
            symbol: s.state == .running ? "pause" : "play", label: action, tint: tint,
            contrast: plain
          ) {
            model.act(.toggle, d.id)
          }
          if s.phase != .focus {
            MicroControl(symbol: "forward.end", label: "跳过休息", tint: tint, contrast: plain) {
              model.act(.skipBreak, d.id)
            }
          }
        }.disabled(!allowed).id(d.id)
      }
    }.frame(width: 294, height: 24)
      .frame(width: 344, height: 145, alignment: .top)
      .overlay {
        SevenSegment(time: d.time, tint: tint).frame(width: 280, height: 87)
          .shadow(color: plain ? .clear : tint.opacity(0.46), radius: 8)
          .contentShape(Rectangle()).onTapGesture { if allowed { model.act(.toggle, d.id) } }
          .id(d.id)
          .accessibilityRepresentation { Text(summary) }.help(summary).offset(y: 5)
      }
      .overlay(alignment: .bottom) {
        let duration = s.durationMs ?? d.milliseconds
        bars(
          count: 28, lit: (d.milliseconds * 28 + duration - 1) / duration, width: 8, height: 5,
          spacing: 2.5
        )
        .padding(.bottom, 6)
      }
      .frame(width: 344, height: 178).background(shell)
      .onAppear { model.setHUD(true) }.onDisappear {
        reset = nil
        model.setHUD(false)
      }
      .onChange(of: d.id) { reset = nil }.onChange(of: d.canAct) { if !d.canAct { reset = nil } }
      .alert(
        "重置当前阶段？", isPresented: Binding(get: { reset != nil }, set: { if !$0 { reset = nil } }),
        presenting: reset
      ) { key in
        Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
        Button("重置", role: .destructive) { model.act(.confirmReset, key) }
      } message: { _ in
        Text("确认期间继续计时。重置保留已完成次数。")
      }
  }
}
