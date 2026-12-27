// The liquid tube. Ported from Cindy's TubeView / LiquidSurface / SloshProfile / GlassSheen
// (makecindy/cindy, Apache-2.0, apps/desktop/native/menubar/macos-menubar-helper.swift), with:
// a gradient liquid in the chosen color scheme, a dashed "where it should be by now" mark, an outline on the
// selected tube, and a gentler hover nudge (half the tilt, about a second, no re-trigger
// while sweeping across the row).
import SwiftUI

struct TubeView: View {
  /// Remaining fraction, 0…1.
  let fill: Double
  let level: Level
  /// Service id, for its color in the 品牌色 scheme.
  let provider: String
  /// Remaining fraction an even spread would leave by now; nil hides the mark.
  var mark: Double?
  var selected = false
  var hovered = false
  let index: Int
  /// Changes each time the panel opens, replaying the rise and slosh.
  let replayToken: Int
  var height: CGFloat = 128

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorStyle) private var style
  @State private var shown = true
  @State private var openedAt: Date?
  @State private var slosh = SloshProfile.random()
  @State private var nudgedAt: Date?
  @State private var nudgeDirection: CGFloat = 1

  private static let inset: CGFloat = 3
  private static let radius: CGFloat = 13
  private static let arrival: Double = 0.5
  private static let sloshTilt: CGFloat = 5.0
  private static let riseShiver: CGFloat = 0.3
  private static let riseRock: CGFloat = 1.1
  private static let riseRockPeriod: Double = 0.34
  private static let sloshDuration: Double = 4.6
  // Hover: softer than Cindy's (1.7 / 0.72 / 0.5 / 2.2) after owner feedback, 2026-12-05.
  private static let nudgeTilt: CGFloat = 0.8
  private static let nudgePeriod: Double = 0.8
  private static let nudgeDecay: Double = 0.32
  private static let nudgeDuration: Double = 1.4
  private static let nudgeCooldown: Double = 1.2

  var body: some View {
    let well = height - Self.inset * 2
    let fraction = max(0, min(1, fill))
    let liquid = fraction > 0 ? max(3, fraction * well) : 0
    let shape = RoundedRectangle(cornerRadius: Self.radius, style: .circular)
    ZStack {
      shape.fill(LinearGradient(colors: [Palette.wellTop, Palette.wellBottom], startPoint: .top, endPoint: .bottom)
        .shadow(.inner(color: Palette.wellShade, radius: 2.5, y: 1)))
      // The liquid lives in a well inset 3pt on every side, so it never touches the wall.
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        surface
          .frame(height: liquid)
          .scaleEffect(x: 1, y: shown ? 1 : 0.001, anchor: .bottom)
      }
      .clipShape(RoundedRectangle(cornerRadius: Self.radius - Self.inset, style: .circular))
      .padding(Self.inset)
      .animation(Motion.liquid, value: liquid)
      if let mark {
        VStack(spacing: 0) {
          Spacer(minLength: 0)
          Line()
            .stroke(Palette.ink3, style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
            .frame(height: 1)
            .padding(.horizontal, Self.inset + 2)
            .padding(.bottom, Self.inset + max(0, min(1, mark)) * well)
        }
        .opacity(shown ? 1 : 0)
        .animation(Motion.liquid, value: mark)
        .help("按时间平均着用，此刻应剩 \(Int((mark * 100).rounded()))%")
      }
      GlassSheen(radius: Self.radius)
      shape.strokeBorder(rim.color, lineWidth: rim.width)
        .animation(Motion.quick, value: selected)
    }
    .background(alignment: .bottom) {
      if let color = Palette.level(level) {
        // A warm glow pooled under a tube that is running low.
        Ellipse()
          .fill(RadialGradient(colors: [color.opacity(0.55), .clear], center: .center, startRadius: 0, endRadius: 20))
          .frame(width: 38, height: 14)
          .blur(radius: 4)
          .offset(y: 7)
          .opacity(0.5)
          .allowsHitTesting(false)
      }
    }
    .frame(maxWidth: 44)
    .frame(height: height)
    .onChange(of: replayToken) { _, _ in replay() }
    .onChange(of: hovered) { _, isHovered in if isHovered { nudge() } }
    .onAppear { replay() }
  }

  /// Selected: a 1.5pt rim (the service's color in 品牌色). In 品牌色 a low or critical tube keeps
  /// its liquid color, so the rim carries the warning.
  private var rim: (color: Color, width: CGFloat) {
    if style.isBrand, let warning = Palette.level(level) { return (warning, 1.5) }
    if selected { return (style.isBrand ? style.tint(for: provider).accent : Palette.ink2, 1.5) }
    return (Palette.ink4, 0.5)
  }

  private var surface: some View {
    let colors = style.liquid(provider, level)
    return TimelineView(.animation(minimumInterval: 1 / 30, paused: (openedAt == nil && nudgedAt == nil) || reduceMotion)) { context in
      let state = surfaceState(at: context.date, fraction: max(0, min(1, fill)))
      let liquid = LiquidSurface(phase: context.date.timeIntervalSinceReferenceDate * 2 * .pi / 3.6 + Double(index) * 1.3,
                                 amplitude: state.ripple, tilt: state.tilt, second: state.second)
      liquid
        .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
        // Light caught at the top of the liquid.
        .overlay(liquid.fill(LinearGradient(colors: [.white.opacity(0.2), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45))))
    }
  }

  private func surfaceState(at now: Date, fraction: Double) -> (ripple: CGFloat, tilt: CGFloat, second: CGFloat) {
    var state = openingState(at: now, fraction: fraction)
    if let nudgedAt {
      let u = now.timeIntervalSince(nudgedAt)
      if u >= 0, u < Self.nudgeDuration {
        let m = CGFloat(0.4 + 0.6 * fraction)
        state.tilt += nudgeDirection * Self.nudgeTilt * m * CGFloat(exp(-u / Self.nudgeDecay) * sin(2 * .pi * u / Self.nudgePeriod))
      }
    }
    return state
  }

  /// Rise, then a damped side-to-side slosh whose size grows with how far the liquid climbed.
  private func openingState(at now: Date, fraction: Double) -> (ripple: CGFloat, tilt: CGFloat, second: CGFloat) {
    guard let openedAt else { return (0, 0, 0) }
    let t = now.timeIntervalSince(openedAt) - Double(index) * 0.06
    let arrival = Self.arrival + slosh.arrivalShift
    let momentum = CGFloat(max(0.04, pow(fraction, 1.5)))
    if t < arrival {
      let p = max(0, t) / arrival
      let rock = Self.riseRock * CGFloat(0.5 + 0.5 * fraction) * CGFloat(sin(.pi * p))
        * CGFloat(sin(2 * .pi * max(0, t) / Self.riseRockPeriod)) * slosh.direction
      return (Self.riseShiver, rock, 0)
    }
    let s = t - arrival
    let tilt = slosh.direction * slosh.strength * Self.sloshTilt * momentum
      * CGFloat(exp(-s / slosh.decay) * sin(2 * .pi * s / slosh.period))
    let second = -slosh.direction * slosh.secondRatio * Self.sloshTilt * momentum
      * CGFloat(exp(-s / (slosh.decay * 0.7)) * sin(2 * .pi * s / (slosh.period * slosh.secondPeriodRatio)))
    return (Self.riseShiver * CGFloat(exp(-s / 0.6)), tilt, second)
  }

  private func nudge() {
    guard !reduceMotion, fill > 0 else { return }
    let now = Date()
    if let nudgedAt, now.timeIntervalSince(nudgedAt) < Self.nudgeCooldown { return }
    nudgeDirection = Bool.random() ? 1 : -1
    nudgedAt = now
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.nudgeDuration + 0.05) {
      if nudgedAt == now { nudgedAt = nil }
    }
  }

  private func replay() {
    guard !reduceMotion else { shown = true; openedAt = nil; return }
    let delay = Double(index) * 0.06
    let started = Date()
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      shown = false
      openedAt = started
      slosh = SloshProfile.random()
    }
    DispatchQueue.main.async {
      withAnimation(Motion.liquid.delay(delay)) { shown = true }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay + Self.arrival + 0.1 + Self.sloshDuration) {
      if openedAt == started { openedAt = nil }
    }
  }
}

private struct Line: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.midY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
    return path
  }
}

/// Soft satin light on the glass: a cylindrical sheen and a hairline rim catch (Cindy).
struct GlassSheen: View {
  let radius: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
    ZStack {
      shape
        .fill(LinearGradient(stops: [
          .init(color: Palette.sheen.opacity(0.06), location: 0),
          .init(color: Palette.sheen.opacity(0.30), location: 0.20),
          .init(color: Palette.sheen.opacity(0.10), location: 0.44),
          .init(color: .clear, location: 0.74),
        ], startPoint: .leading, endPoint: .trailing))
        .mask(LinearGradient(stops: [
          .init(color: .white, location: 0),
          .init(color: .white.opacity(0.45), location: 0.34),
          .init(color: .clear, location: 0.68),
        ], startPoint: .top, endPoint: .bottom))
      shape.strokeBorder(LinearGradient(stops: [
        .init(color: Palette.sheen.opacity(0.72), location: 0),
        .init(color: Palette.sheen.opacity(0.16), location: 0.28),
        .init(color: .clear, location: 0.56),
      ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.5)
    }
    .clipShape(shape)
    .allowsHitTesting(false)
  }
}

/// One opening's slosh, drawn anew each time so no two openings move alike (Cindy).
struct SloshProfile {
  var direction: CGFloat
  var strength: CGFloat
  var period: Double
  var decay: Double
  var secondRatio: CGFloat
  var secondPeriodRatio: Double
  var arrivalShift: Double

  static func random() -> SloshProfile {
    SloshProfile(direction: Bool.random() ? 1 : -1, strength: .random(in: 0.8...1.15), period: .random(in: 0.82...1.12),
                 decay: .random(in: 1.0...1.5), secondRatio: .random(in: 0.18...0.4),
                 secondPeriodRatio: .random(in: 0.4...0.55), arrivalShift: .random(in: -0.06...0.08))
  }
}

/// Liquid whose top edge waves (`amplitude`), leans (`tilt`) and bows (`second`), meeting the
/// walls in a soft 4pt corner. Zero everywhere is a flat surface (Cindy).
struct LiquidSurface: Shape {
  var phase: Double
  var amplitude: CGFloat
  var tilt: CGFloat = 0
  var second: CGFloat = 0

  func path(in rect: CGRect) -> Path {
    var path = Path()
    guard rect.width > 0, rect.height > 0 else { return path }
    let amp = min(amplitude, rect.height / 4)
    let k = 2 * Double.pi / (Double(rect.width) * 1.35)
    func y(_ x: CGFloat) -> CGFloat {
      let wave = 0.65 * sin(k * Double(x) + phase) + 0.35 * sin(1.7 * k * Double(x) - 1.3 * phase)
      let u = Double(x / rect.width)
      return rect.minY + amp * CGFloat(1 + wave) - CGFloat(Double(tilt) * (1 - 2 * u) + Double(second) * cos(2 * .pi * u))
    }
    let corner = min(4, rect.height / 2, rect.width / 4)
    path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX, y: y(0) + corner))
    path.addQuadCurve(to: CGPoint(x: rect.minX + corner, y: y(corner)), control: CGPoint(x: rect.minX, y: y(0)))
    for step in 1..<16 {
      let x = corner + (rect.width - 2 * corner) * CGFloat(step) / 16
      path.addLine(to: CGPoint(x: rect.minX + x, y: y(x)))
    }
    path.addLine(to: CGPoint(x: rect.maxX - corner, y: y(rect.width - corner)))
    path.addQuadCurve(to: CGPoint(x: rect.maxX, y: y(rect.width) + corner), control: CGPoint(x: rect.maxX, y: y(rect.width)))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    path.closeSubpath()
    return path
  }
}

/// An integer that counts up from zero alongside the rising liquid each time the panel opens.
/// The final text reserves the width, so neighbors never shift (Cindy's CountUpText, simplified).
struct CountUpText: View {
  let value: Int
  let font: Font
  let replayToken: Int
  var delay: Double = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var progress: Double = 1

  var body: some View {
    Text(String(value))
      .font(font.monospacedDigit())
      .opacity(0)
      .modifier(CountUpModifier(progress: progress, value: value, font: font))
      .accessibilityLabel(String(value))
      .onAppear(perform: replay)
      .onChange(of: replayToken) { _, _ in replay() }
  }

  private func replay() {
    guard !reduceMotion else { progress = 1; return }
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { progress = 0 }
    DispatchQueue.main.async { withAnimation(Motion.liquid.delay(delay)) { progress = 1 } }
  }
}

private struct CountUpModifier: ViewModifier, Animatable {
  var progress: Double
  let value: Int
  let font: Font

  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    content.overlay(alignment: .trailing) {
      Text(String(Int((Double(value) * progress).rounded()))).font(font.monospacedDigit()).accessibilityHidden(true)
    }
  }
}
