// 今日账单: a day's spend per model, or the last 7 or 30 days' added up, drawn as a thermal-printer
// receipt (design drafts: design/today-bill-*.png, past-bill-*.png, summary-bill-*.png; prototype
// `?demo=warn`, then 今日账单, in prototype/public/bill.js).
// - The tabs and the calendar (BillCalendar) choose the bill; each choice prints a new receipt.
// - Opening it prints the receipt: the paper steps out of the slot, each line darkens as it
//   passes, share bars fill, the total counts up, and the paper is torn off. With sound
//   (ReceiptSound), unless 设置 › 账单音效 or the system's UI sound effects are off.
// - Pulling the paper down (drag, or a two-finger swipe) past the mark tears it off, recounts
//   and prints a new one.
// - While a bill that includes today is on screen the store recounts every minute; changed amounts
//   roll and flash. A past day's says 已结账 and stays as it is.
import AppKit
import SwiftUI

struct BillView: View {
  private static let calendarTop: CGFloat = 46
  @ObservedObject var store: UsageStore
  let onBack: () -> Void
  @State private var phase: PrintPhase = .idle

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 4) {
        IconButton(systemName: "chevron.left", help: "返回", action: onBack)
        BillTabs(scope: store.billScope) { store.showBill($0) }
        DateButton(scope: store.billScope, open: store.billCalendarOpen) { store.billCalendarOpen.toggle() }
        Spacer(minLength: 0)
        let live = store.billScope.includesToday
        LiveBadge(text: phase.text ?? (store.billLoading && live ? "统计中…" : live ? "实时" : "已结账"), live: live)
          .help((live ? "打开时每分钟重新统计一次" : "这天已经过完，不再每分钟重算") + "；把小票往下拉可以重新打印")
      }
      .padding(.leading, 8)
      .padding(.trailing, 14)
      .frame(height: 30)
      .padding(.top, 12)
      .padding(.bottom, 8)

      Printer(bill: store.bill, scope: store.billScope, phase: $phase, calendarOpen: $store.billCalendarOpen,
              onPick: { store.showBill($0) }, onReprint: { store.refreshCosts(fresh: true) })
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
    }
    .frame(minHeight: store.billCalendarOpen ? Self.calendarTop + BillCalendar.maxHeight + 12 : nil, alignment: .top)
    .overlay(alignment: .topLeading) {
      if store.billCalendarOpen {
        ZStack(alignment: .topLeading) {
          // A click anywhere below the header closes the calendar.
          Color.clear.contentShape(Rectangle()).onTapGesture { store.billCalendarOpen = false }
          BillCalendar(days: store.billDays, scope: store.billScope) { store.showBill($0) }
            .padding(.leading, 60)
        }
        .padding(.top, Self.calendarTop)
        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: UnitPoint(x: 0.62, y: 0))))
      }
    }
    .animation(Motion.quick, value: store.billCalendarOpen)
    .onAppear { store.setBillVisible(true) }
    .onDisappear { store.setBillVisible(false) }
  }
}

enum PrintPhase: Equatable {
  case idle, printing, pulling, armed

  var text: String? {
    switch self {
    case .idle: return nil
    case .printing: return "打印中…"
    case .pulling: return "下拉重打"
    case .armed: return "松手重打"
    }
  }
}

private struct LiveBadge: View {
  let text: String
  let live: Bool

  var body: some View {
    HStack(spacing: 6) {
      if live { LiveDot() } else { Circle().fill(Palette.ink3).frame(width: 6, height: 6) }
      Text(text).font(.system(size: 11.5)).foregroundStyle(Palette.ink3).lineLimit(1).fixedSize()
    }
  }
}

private struct LiveDot: View {
  @State private var dim = false

  var body: some View {
    Circle()
      .fill(Receipt.live)
      .frame(width: 6, height: 6)
      .shadow(color: Receipt.live.opacity(0.8), radius: 3)
      .opacity(dim ? 0.35 : 1)
      .onAppear { withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { dim = true } }
  }
}

/// Today, yesterday, the last 7 and 30 days. The receipt itself carries the bill's title.
private struct BillTabs: View {
  let scope: BillScope
  let onPick: (BillScope) -> Void

  var body: some View {
    HStack(spacing: 1) {
      Tab(title: "今日", help: "今天的账单", selected: scope == .today) { onPick(.today) }
      Tab(title: "昨日", help: "昨天的账单（⌘Y）", selected: scope == .yesterday()) { onPick(.yesterday()) }
      Tab(title: "7 天", help: "最近 7 天，含今天", selected: scope == .range(7)) { onPick(.range(7)) }
      Tab(title: "30 天", help: "最近 30 天，含今天", selected: scope == .range(30)) { onPick(.range(30)) }
    }
    .padding(2)
    .background(RoundedRectangle(cornerRadius: 9).fill(Palette.ink5))
  }

  private struct Tab: View {
    let title: String
    let help: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
      Button(action: action) {
        Text(title)
          .font(.system(size: 12, weight: selected ? .semibold : .regular))
          .foregroundStyle(selected ? Palette.card : hovered ? Palette.ink : Palette.ink2)
          .lineLimit(1)
          .fixedSize()
          .padding(.horizontal, 8)
          .frame(height: 22)
          .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Palette.ink : .clear))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovered = $0 }
      .help(help)
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }
}

/// Opens the calendar. While another day is shown it carries that day's date.
private struct DateButton: View {
  let scope: BillScope
  let open: Bool
  let action: () -> Void
  @State private var hovered = false

  private var date: String? {
    if case .day(let date) = scope, scope != .yesterday() { return Receipt.monthDay(date) }
    return nil
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "calendar").font(.system(size: 12.5, weight: .medium))
        if let date { Text(date).font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize() }
      }
      .foregroundStyle(date != nil ? Palette.card : hovered || open ? Palette.ink : Palette.ink2)
      .padding(.horizontal, 6)
      .frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 9).fill(date != nil ? Palette.ink : hovered || open ? Palette.ink5 : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help("选日期")
    .accessibilityLabel("选日期")
  }
}

// MARK: - Printer and paper

private enum Receipt {
  static let paper = Palette.dynamic(Palette.hex(0xF7F3EA), Palette.hex(0xE9E3D7))
  static let ink = Color(nsColor: Palette.hex(0x2B2620))
  static let ink2 = Color(nsColor: Palette.hex(0x2B2620, 0.62))
  static let ink3 = Color(nsColor: Palette.hex(0x2B2620, 0.42))
  static let rule = Color(nsColor: Palette.hex(0x2B2620, 0.28))
  static let live = Color(nsColor: Palette.hex(0x35D5C1))
  static let mono = Font.system(size: 11.5, design: .monospaced)
  /// The coordinate space lines measure their position in, to know when the paper reaches them.
  static let space = "receipt"

  /// "12/09": two digits each, so dates line up.
  static func monthDay(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.month, .day], from: date)
    return String(format: "%02d/%02d", c.month ?? 0, c.day ?? 0)
  }

  /// A receipt prints in one ink; the service color only marks its logo and its share of the mix.
  static func color(_ service: String) -> Color {
    switch service {
    case "claude": return Color(nsColor: Palette.hex(0xD97757))
    case "codex": return Color(nsColor: Palette.hex(0x6F8FF5))
    case "antigravity": return Color(nsColor: Palette.hex(0x3FA46A))
    case "grok": return Color(nsColor: Palette.hex(0x5C5750))
    default: return ink2
    }
  }
}

/// The print under way: when it started and when each step lands. Set once per print (nil when
/// none), so lines can time their own darkening instead of being told about every step.
struct PrintPlan: Equatable {
  let id: Int
  let start: ContinuousClock.Instant
  let times: [Double]

  /// When the paper reaches a line whose top is `top` pt down the receipt.
  func reaches(_ top: CGFloat) -> ContinuousClock.Instant {
    let index = min(times.count - 1, max(0, Int(((top + 4) / Feed.step).rounded(.down))))
    return start + .seconds(times[index])
  }
}

private struct PrintPlanKey: EnvironmentKey {
  static let defaultValue: PrintPlan? = nil
}

private extension EnvironmentValues {
  var printPlan: PrintPlan? {
    get { self[PrintPlanKey.self] }
    set { self[PrintPlanKey.self] = newValue }
  }
}

/// Timings shared with the prototype (bill.js): the paper advances 14 pt a step; steps come
/// slowly at first, then every 24 ms, slowing again for the last four.
enum Feed {
  static let step: CGFloat = 14
  static func gap(_ k: Int, last: Int) -> Double {
    Double(k < 5 ? 46 - k * 5 : last - k < 4 ? 26 + (4 - (last - k)) * 6 : 24) / 1000
  }
  /// How far the paper follows a pull: it gives at first and stiffens, up to ~110 pt.
  static func rubber(_ d: CGFloat) -> CGFloat { 110 * (1 - exp(-max(0, d) / 150)) }
  static let threshold: CGFloat = 58
}

private struct Printer: View {
  let bill: Bill?
  let scope: BillScope
  @Binding var phase: PrintPhase
  /// The calendar lies over the paper: a swipe there must not pull it. A binding, because the
  /// wheel monitor keeps the copy of this view it was made in.
  @Binding var calendarOpen: Bool
  let onPick: (BillScope) -> Void
  let onReprint: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var session = 0
  @State private var head = CGFloat.infinity
  @State private var plan: PrintPlan?
  @State private var paperHeight: CGFloat = 0
  @State private var jitter = false
  @State private var jolt = 0
  @State private var pull: CGFloat = 0
  @State private var pullDistance: CGFloat = 0
  @State private var tearing = false
  @State private var wheelPulling = false
  @State private var wheelMonitor: Any?

  var body: some View {
    VStack(spacing: 0) {
      // The printer's mouth: the paper comes out from under it, and it shakes while printing.
      RoundedRectangle(cornerRadius: 6)
        .fill(LinearGradient(colors: [Color(nsColor: Palette.hex(0x0C0B0A)), Color(nsColor: Palette.hex(0x2A2622))],
                             startPoint: .top, endPoint: .bottom))
        .frame(height: 10)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
        .offset(y: jitter ? 0.6 : 0)
        .zIndex(1)
      feed
        .padding(.horizontal, 10)
        .padding(.top, -4)
    }
    .onAppear {
      ReceiptSound.shared.prepare()
      if bill != nil { session += 1 }
      wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in wheel(event) ? nil : event }
    }
    .onDisappear {
      if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
      wheelMonitor = nil
    }
    // The first count can land after the page opened: print it then. Another day or summary
    // prints its own receipt, even if this one is still printing or half pulled.
    .onChange(of: bill?.scope) { old, new in
      guard new != nil, old != nil || session == 0 else { return }
      if !reduceMotion { head = 0 } // Hidden until its print starts, a frame or two from now.
      pull = 0
      pullDistance = 0
      wheelPulling = false
      phase = .idle
      session += 1
    }
    .task(id: session) { await print() }
  }

  /// The paper below the slot. Above the receipt hangs blank paper that shows when it is pulled
  /// down; the mask hides everything above the slot.
  private var feed: some View {
    // The text is only redrawn when the bill changes (`equatable`), not on every step; each
    // step moves just the mask and the sheet's edge.
    Paper(bill: bill, scope: scope, onPick: onPick)
      .equatable()
      .environment(\.printPlan, plan)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paperHeight = $0 }
      .mask(alignment: .top) { Rectangle().frame(height: head.isFinite ? max(0, head) : nil) }
      .background {
        // The paper and its shadow are one plain shape under the text: the shadow is cast by
        // the shape alone, not by a snapshot of the whole receipt redrawn every step.
        PaperSheet(revealed: head.isFinite ? max(0, head) : nil)
          .fill(Receipt.paper)
          .shadow(color: .black.opacity(0.28), radius: 6, y: 5)
          // Hit area: the receipt only, not the blank paper above it hidden in the slot, which
          // sits over the header (a mask hides it but does not stop clicks).
          .contentShape(Rectangle())
      }
      .keyframeAnimator(initialValue: Jolt(), trigger: jolt) { content, value in
        content.offset(y: value.y).rotationEffect(.degrees(value.angle), anchor: .top)
      } keyframes: { _ in
        KeyframeTrack(\.y) {
          CubicKeyframe(5, duration: 0.14); CubicKeyframe(-2, duration: 0.17)
          CubicKeyframe(1, duration: 0.14); CubicKeyframe(0, duration: 0.11)
        }
        KeyframeTrack(\.angle) {
          CubicKeyframe(0.5, duration: 0.14); CubicKeyframe(-0.25, duration: 0.17)
          CubicKeyframe(0.08, duration: 0.14); CubicKeyframe(0, duration: 0.11)
        }
      }
      .offset(y: pull)
      .rotationEffect(.degrees(tearing ? 2.5 : 0), anchor: .top)
      .opacity(tearing ? 0 : 1)
      .gesture(
        DragGesture(minimumDistance: 2)
          .onChanged { value in
            guard !busy || phase == .pulling || phase == .armed else { return }
            pullTo(value.translation.height)
          }
          .onEnded { _ in if phase == .pulling || phase == .armed { release() } }
      )
      .overlay(alignment: .top) {
        // Shade where the paper leaves the slot; it stays put while the paper moves under it.
        LinearGradient(colors: [.black.opacity(0.10), .clear], startPoint: .top, endPoint: .bottom)
          .frame(height: 14)
          .allowsHitTesting(false)
      }
      .mask { Rectangle().padding(.horizontal, -40).padding(.bottom, -600) }
  }

  private var busy: Bool { phase == .printing || tearing }

  // MARK: Printing

  private func print() async {
    guard session > 0, bill != nil else { return }
    guard !reduceMotion else { head = .infinity; return }
    let id = session
    // A new bill's receipt has to be laid out before it is measured.
    if head == 0 { try? await Task.sleep(for: .milliseconds(30)) }
    var wait = 0
    while paperHeight <= 0 && wait < 20 {
      wait += 1
      try? await Task.sleep(for: .milliseconds(30))
    }
    let last = Int(ceil(paperHeight / Feed.step))
    guard last > 0 else { return }
    // Every step's time, from now: the sound is rendered from the same schedule, and the steps
    // wait for these instants rather than sleeping step by step, so the two stay together.
    var times = [0.06]
    for k in 1..<last { times.append(times[k - 1] + Feed.gap(k, last: last)) }
    let started = ContinuousClock.now
    ReceiptSound.shared.printing(ticks: times, tearAt: times[last - 1])
    head = 0
    plan = PrintPlan(id: id, start: started, times: times)
    phase = .printing
    func finish() { head = .infinity; plan = nil; jitter = false; if phase == .printing { phase = .idle } }
    do {
      for (index, time) in times.enumerated() {
        try await Task.sleep(until: started + .seconds(time), clock: .continuous)
        head = index == last - 1 ? paperHeight : min(paperHeight, CGFloat(index + 1) * Feed.step)
        jitter.toggle()
      }
    } catch {
      // Another bill was chosen: its own print has taken over the paper and the sound.
      guard id == session else { return }
      ReceiptSound.shared.stopPrinting()
      finish()
      return
    }
    finish()
    jolt += 1
  }

  // MARK: Pull to reprint

  private func pullTo(_ distance: CGFloat) {
    pullDistance = max(0, distance)
    pull = Feed.rubber(pullDistance)
    let armed = pull >= Feed.threshold
    if armed != (phase == .armed), armed { ReceiptSound.shared.click() }
    phase = armed ? .armed : .pulling
  }

  private func release() {
    if phase == .armed {
      ReceiptSound.shared.tearOff()
      withAnimation(.timingCurve(0.5, 0, 0.9, 0.5, duration: 0.3)) {
        tearing = true
        pull += 80
      } completion: {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { tearing = false; pull = 0; pullDistance = 0 }
        phase = .idle
        onReprint()
        session += 1
      }
    } else {
      phase = .idle
      pullDistance = 0
      withAnimation(.spring(response: 0.42, dampingFraction: 0.55)) { pull = 0 }
    }
  }

  /// A two-finger swipe down pulls the paper the same way; lifting the fingers lets go. Momentum
  /// events after the lift are ignored. Returns whether the event was used.
  private func wheel(_ event: NSEvent) -> Bool {
    guard event.momentumPhase.isEmpty, event.hasPreciseScrollingDeltas, !calendarOpen else { return false }
    if event.phase.contains(.began) {
      wheelPulling = !busy
      pullDistance = 0
      return wheelPulling
    }
    guard wheelPulling else { return false }
    if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
      wheelPulling = false
      if phase == .pulling || phase == .armed { release() }
      return true
    }
    // With natural scrolling, fingers moving down give a positive delta.
    let distance = pullDistance + event.scrollingDeltaY
    if distance > 0 || phase == .pulling || phase == .armed { pullTo(distance) }
    return true
  }
}

private struct Jolt {
  var y: CGFloat = 0
  var angle: Double = 0
}

/// One printed line: pale while the print head is above it, darkening as the paper passes.
/// `content` gets whether it has been printed, to start its own motion (share bars, the total) at
/// that moment. The line works out when the paper reaches it from the print plan and waits for
/// that instant; nothing is recomputed while the paper moves.
private struct Printed<Content: View>: View {
  @Environment(\.printPlan) private var plan
  @State private var top: CGFloat?
  @State private var inked = true
  let content: (Bool) -> Content

  init(@ViewBuilder _ content: @escaping (Bool) -> Content) { self.content = content }

  var body: some View {
    content(inked)
      .opacity(inked ? 1 : 0.22)
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Receipt.space)).minY } action: { top = $0 }
      .task(id: "\(plan?.id ?? -1)/\(top == nil)") { await follow() }
  }

  private func follow() async {
    guard let plan, let top else {
      if !inked { inked = true }
      return
    }
    let reached = plan.reaches(top)
    guard ContinuousClock.now < reached else { inked = true; return }
    var quiet = Transaction()
    quiet.disablesAnimations = true
    withTransaction(quiet) { inked = false }
    do { try await Task.sleep(until: reached, clock: .continuous) } catch { return }
    withAnimation(.easeOut(duration: 0.42)) { inked = true }
  }
}

private extension View {
  func printed() -> some View { Printed { _ in self } }

  /// A recounted amount: its ink flashes once.
  func flashOnChange(of value: Double) -> some View { modifier(InkFlash(value: value)) }
}

private struct InkFlash: ViewModifier {
  let value: Double
  @State private var lit = false

  func body(content: Content) -> some View {
    content
      .background(RoundedRectangle(cornerRadius: 2).fill(Receipt.ink.opacity(lit ? 0.14 : 0)).padding(-3))
      .onChange(of: value) { _, _ in
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { lit = true }
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.63).delay(0.27)) { lit = false } }
      }
  }
}

/// An amount that counts to its new value instead of jumping.
private struct MoneyText: View, Animatable {
  var value: Double
  var animatableData: Double {
    get { value }
    set { value = newValue }
  }

  var body: some View { Text(Format.money(value, code: "USD")) }
}

private extension Animation {
  /// Amounts rolling to a recounted value.
  static let roll = Animation.timingCurve(0.33, 1, 0.68, 1, duration: 0.6)
}

private struct Paper: View, Equatable {
  let bill: Bill?
  let scope: BillScope
  let onPick: (BillScope) -> Void

  /// The closure is left out: it always does the same.
  nonisolated static func == (a: Paper, b: Paper) -> Bool { a.bill == b.bill && a.scope == b.scope }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      head
      Rule(style: .dash).padding(.vertical, 10).printed()
      if let bill, !bill.isEmpty {
        if bill.isSummary {
          Printed { inked in DayChart(days: bill.days, peak: bill.peakDay, grown: inked, onPick: onPick) }
          Rule(style: .dash).padding(.vertical, 10).printed()
        }
        columns.printed()
        ForEach(Array(bill.services.enumerated()), id: \.element.id) { index, service in
          if index > 0 { Rule(style: .dot).padding(.vertical, 8).printed() }
          ServiceBlock(service: service, total: bill.total, top: bill.services.flatMap(\.lines).compactMap(\.cost).max() ?? 0,
                       compact: bill.isSummary)
        }
        Rule(style: .double).padding(.vertical, 10).printed()
        totals(bill)
      } else {
        Text(emptyText)
          .font(Receipt.mono)
          .foregroundStyle(Receipt.ink2)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 18)
          .printed()
      }
      Rule(style: .dash).padding(.vertical, 10).printed()
      foot
    }
    .padding(.horizontal, 16)
    .padding(.top, 18)
    .padding(.bottom, 26)
    .foregroundStyle(Receipt.ink)
    .monospacedDigit()
    .coordinateSpace(name: Receipt.space)
  }

  private var head: some View {
    VStack(spacing: 2) {
      Text("AI 用量 · \(scope.title())").font(.system(size: 14, weight: .bold)).tracking(1.1).printed()
      Text(stamp).font(.system(size: 11, design: .monospaced)).foregroundStyle(Receipt.ink2).printed()
      Text(number).font(.system(size: 11, design: .monospaced)).tracking(1.3).foregroundStyle(Receipt.ink3).printed()
    }
    .frame(maxWidth: .infinity)
  }

  private var emptyText: String {
    if bill == nil { return "正在统计用量…" }
    switch scope {
    case .today: return "今天还没有用量"
    case .day: return "这天没有用量"
    case .range: return "这段时间没有用量"
    }
  }

  private var columns: some View {
    HStack(spacing: 8) {
      Text("模型").frame(maxWidth: .infinity, alignment: .leading)
      Text("TOKENS").frame(width: 56, alignment: .trailing)
      Text("金额").frame(width: 66, alignment: .trailing)
    }
    .font(.system(size: 10, design: .monospaced))
    .tracking(1)
    .foregroundStyle(Receipt.ink3)
    .padding(.bottom, 4)
  }

  private func totals(_ bill: Bill) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Printed { inked in
        HStack(alignment: .firstTextBaseline) {
          Text("合计").font(.system(size: 13, weight: .bold))
          Spacer(minLength: 0)
          // Counts up from $0 as this line prints, then rolls with each recount.
          MoneyText(value: inked ? bill.total : 0)
            .font(Typeface.number(30))
            .animation(.timingCurve(0.33, 1, 0.68, 1, duration: 0.7), value: inked)
            .animation(.roll, value: bill.total)
            .flashOnChange(of: bill.total)
        }
      }
      HStack(spacing: 8) {
        Text("\(bill.modelCount) 个模型 · \(Format.tokensCN(bill.tokens)) tokens")
        Spacer(minLength: 0)
        if bill.isSummary {
          Text("日均 \(Format.money(bill.averageDay, code: "USD"))").help("按有用量的 \(bill.usedDays) 天算")
        }
      }
      .font(.system(size: 10.5, design: .monospaced))
      .foregroundStyle(Receipt.ink2)
      .printed()
      Printed { inked in MixBar(services: bill.services, grown: inked) }
        .frame(height: 8)
        .padding(.top, 6)
    }
  }

  private var foot: some View {
    VStack(spacing: 2) {
      Text("按 API 公开价估算，不是实际扣款").printed()
      if bill?.hasBorrowedPrice == true {
        Text(PriceTable.neonSNote).help("可以在 设置 › 账单计价 里关掉").printed()
      }
      Text(bill?.pricesCheckedAt.map { "价格表 LiteLLM · \(Format.time($0)) 已核对" } ?? "价格表 LiteLLM · 还没取到")
        .help("Claude、Codex 用 CodexBar 算的价；Antigravity 按 LiteLLM 公开价格表算，价格表每 5 分钟和 GitHub 核对一次")
        .printed()
      Barcode(seed: number)
        .frame(width: 200, height: 26)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .printed()
      Text("— 谢谢惠顾 —").tracking(2).printed()
    }
    .font(.system(size: 10, design: .monospaced))
    .foregroundStyle(Receipt.ink3)
    .frame(maxWidth: .infinity)
  }

  private var countedAt: Date { bill?.generatedAt ?? Date() }
  /// The first day of a summary.
  private var firstDay: Date? {
    if case .range(let count) = scope { BillBook.day(1 - count, from: countedAt) } else { nil }
  }

  /// "2026/12/08 周二  21:30" today, "2026/12/07 周一  全天", "2026/12/02 – 12/08".
  private var stamp: String {
    let date = if case .day(let day) = scope { day } else { countedAt }
    let c = Calendar.current.dateComponents([.year, .weekday, .hour, .minute], from: firstDay ?? date)
    let start = String(format: "%04d/", c.year ?? 0) + Receipt.monthDay(firstDay ?? date)
    if firstDay != nil { return "\(start) – \(Receipt.monthDay(date))" }
    let time = scope == .today ? String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0) : "全天"
    return "\(start) 周\(Format.weekdays[((c.weekday ?? 1) - 1) % 7])  \(time)"
  }

  /// "No.20261208", "No.20261202-1208".
  private var number: String {
    let date = if case .day(let day) = scope { day } else { countedAt }
    func digits(_ date: Date) -> String { BillBook.keyFormatter.string(from: date).replacingOccurrences(of: "-", with: "") }
    return firstDay.map { "No.\(digits($0))-\(digits(date).suffix(4))" } ?? "No.\(digits(date))"
  }
}

// MARK: - Lines

private struct ServiceBlock: View {
  let service: Bill.Service
  let total: Double
  /// The largest line's cost: the share bars are scaled to it.
  let top: Double
  /// A summary: lines without share bars, to leave room for the days.
  let compact: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        ProviderLogo(id: service.id, size: 12).foregroundStyle(Receipt.color(service.id))
        Text(service.name).font(.system(size: 12, weight: .bold))
        Spacer(minLength: 0)
        MoneyText(value: service.subtotal).font(Receipt.mono.weight(.semibold))
          .animation(.roll, value: service.subtotal)
          .flashOnChange(of: service.subtotal)
      }
      .padding(.bottom, 3)
      .printed()
      ForEach(service.lines) { line in
        Printed { inked in LineRow(line: line, total: total, top: top, compact: compact, printed: inked) }
      }
    }
  }
}

private struct LineRow: View {
  let line: Bill.Line
  let total: Double
  let top: Double
  let compact: Bool
  /// The share bar fills once the line is printed.
  let printed: Bool

  var body: some View {
    VStack(spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(line.name)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
          .help(line.folded.isEmpty ? line.model + (line.borrowedPrice ? "\n" + PriceTable.neonSNote : "") : line.folded.map { "\($0.name)  \($0.cost.map { Format.money($0, code: "USD") } ?? "未计价")" }.joined(separator: "\n"))
        Text(Format.tokensCN(line.tokens)).foregroundStyle(Receipt.ink2).frame(width: 56, alignment: .trailing)
        Group {
          if let cost = line.cost {
            MoneyText(value: cost).fontWeight(.semibold)
              .animation(.roll, value: cost)
              .flashOnChange(of: cost)
          } else {
            Text("未计价").foregroundStyle(Receipt.ink3).help("LiteLLM 价格表里没有这个模型的公开价")
          }
        }
        .frame(width: 66, alignment: .trailing)
      }
      .font(Receipt.mono)
      if !compact {
        HStack(spacing: 8) {
          HatchBar(fraction: printed && top > 0 ? (line.cost ?? 0) / top : 0)
            .frame(height: 5)
            .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.52), value: printed)
            .animation(.roll, value: line.cost)
          Text(share).font(.system(size: 10, design: .monospaced)).foregroundStyle(Receipt.ink3)
            .frame(width: 66, alignment: .trailing)
        }
      }
    }
    .padding(.leading, 18)
    .padding(.vertical, compact ? 2.5 : 3)
  }

  private var share: String {
    guard let cost = line.cost, total > 0 else { return "—" }
    let part = cost / total
    return part < 0.01 ? "<1%" : "\(Int((part * 100).rounded()))%"
  }
}

/// The line's share, printed as hatching: dark up to the share, faint after. Both rows of
/// stripes are drawn once; the dark row is shown through a mask that is scaled, so filling and
/// sliding move a layer instead of redrawing stripes every frame.
private struct HatchBar: View {
  let fraction: Double

  var body: some View {
    ZStack {
      Hatch(opacity: 0.09)
      Hatch(opacity: 0.78)
        .mask(alignment: .leading) {
          // A started bar always shows its first stripe.
          Rectangle().scaleEffect(x: fraction > 0 ? min(1, max(fraction, 0.012)) : 0, y: 1, anchor: .leading)
        }
    }
  }
}

private struct Hatch: View {
  let opacity: Double

  var body: some View {
    Canvas { context, size in
      var x: CGFloat = 0
      while x < size.width {
        context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(Receipt.ink.opacity(opacity)))
        x += 3
      }
    }
  }
}

/// A summary's days as columns of stripes, scaled to the day that cost most; a click opens that
/// day's bill. The stripes are drawn once, behind a mask of one bar per day that grows as the chart
/// prints, as in `HatchBar`.
private struct DayChart: View {
  let days: [Bill.Day]
  let peak: Bill.Day?
  let grown: Bool
  let onPick: (BillScope) -> Void
  @State private var hovered: Date?

  private var gap: CGFloat { days.count > 10 ? 2 : 6 }

  var body: some View {
    VStack(spacing: 3) {
      HStack {
        Text("每天")
        Spacer(minLength: 0)
        if let peak, peak.total > 0 { Text("最高 \(Receipt.monthDay(peak.date)) \(Format.money(peak.total, code: "USD"))") }
      }
      stripes
        .mask {
          HStack(alignment: .bottom, spacing: gap) {
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
              Rectangle()
                .scaleEffect(y: grown ? height(day) : 0, anchor: .bottom)
                .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.48).delay(Double(index) * 0.012), value: grown)
                .animation(.roll, value: day.total)
            }
          }
        }
        .overlay {
          HStack(spacing: gap) {
            ForEach(days) { day in
              Button { onPick(.on(day.date)) } label: {
                Rectangle().fill(Receipt.ink.opacity(hovered == day.date ? 0.10 : 0)).contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(!day.used)
              .onHover { inside in if inside { hovered = day.used ? day.date : nil } else if hovered == day.date { hovered = nil } }
              .help(label(day))
              .accessibilityLabel(label(day))
            }
          }
        }
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(Receipt.rule).frame(height: 1).offset(y: 1) }
      HStack(spacing: gap) {
        if days.count > 10 {
          if let first = days.first, let last = days.last {
            Text(Receipt.monthDay(first.date))
            Spacer(minLength: 0)
            Text(Receipt.monthDay(last.date))
          }
        } else {
          ForEach(days) { Text(Receipt.monthDay($0.date)).fixedSize().frame(maxWidth: .infinity) }
        }
      }
      .padding(.top, 1)
    }
    .font(.system(size: 10, design: .monospaced))
    .foregroundStyle(Receipt.ink3)
  }

  private var stripes: some View {
    Canvas { context, size in
      var y = size.height - 2
      while y > -2 {
        context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 2)), with: .color(Receipt.ink.opacity(0.78)))
        y -= 3
      }
    }
  }

  /// A day with any use shows at least its first stripe.
  private func height(_ day: Bill.Day) -> Double {
    guard day.used else { return 0 }
    return max(2.0 / 48, day.total / max(peak?.total ?? 0, 0.0001))
  }

  private func label(_ day: Bill.Day) -> String {
    "\(Format.monthDay(day.date)) · \(day.used ? Format.money(day.total, code: "USD") : "没有用量")"
  }
}

/// Each service's share of the bill's spend. The segments grow from the left, one after another,
/// when the line prints.
struct MixBar: View {
  let services: [Bill.Service]
  let grown: Bool

  /// Shares of the width, none under 3 pt; what the smallest gain comes off the others, so the
  /// bar never runs past the paper.
  nonisolated static func widths(_ values: [Double], in width: CGFloat) -> [CGFloat] {
    let least: CGFloat = 3
    var small = Set<Int>()
    while true {
      let rest = values.indices.filter { !small.contains($0) }
      let sum = rest.reduce(0) { $0 + values[$1] }
      let room = max(0, width - CGFloat(small.count) * least)
      let tooSmall = rest.filter { room * values[$0] / max(sum, 0.0001) < least }
      if tooSmall.isEmpty || tooSmall.count == rest.count {
        return values.indices.map { small.contains($0) ? least : max(least, room * values[$0] / max(sum, 0.0001)) }
      }
      small.formUnion(tooSmall)
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let parts = services.filter { $0.subtotal > 0 }
      let widths = Self.widths(parts.map(\.subtotal), in: proxy.size.width - CGFloat(max(0, parts.count - 1)) * 2)
      HStack(spacing: 2) {
        ForEach(Array(parts.enumerated()), id: \.element.id) { index, service in
          RoundedRectangle(cornerRadius: 1)
            .fill(Receipt.color(service.id))
            .frame(width: widths[index])
            .scaleEffect(x: grown ? 1 : 0, anchor: .leading)
            .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.56).delay(Double(index) * 0.09), value: grown)
            .help("\(service.name) \(Format.money(service.subtotal, code: "USD"))")
        }
      }
      .animation(Motion.fill, value: parts.map(\.subtotal))
    }
  }
}

private struct Rule: View {
  enum Style { case dash, dot, double }
  let style: Style

  var body: some View {
    switch style {
    case .double:
      VStack(spacing: 2) { line; line }
    default:
      line
    }
  }

  private var line: some View {
    GeometryReader { proxy in
      Path { path in
        path.move(to: CGPoint(x: 0, y: 0.5))
        path.addLine(to: CGPoint(x: proxy.size.width, y: 0.5))
      }
      .stroke(Receipt.rule, style: StrokeStyle(lineWidth: 1, dash: style == .dash ? [4, 3] : style == .dot ? [1.5, 2.5] : []))
    }
    .frame(height: 1)
  }
}

/// Bars from the receipt number, so the same day always prints the same code.
private struct Barcode: View {
  let seed: String

  var body: some View {
    Canvas { context, size in
      // A small LCG seeded from the text: about 45 bars and gaps of 1–3 units.
      var state = seed.unicodeScalars.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1.value)) &* 1099511628211 }
      var widths: [Int] = []
      for _ in 0..<90 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        widths.append(1 + Int((state >> 33) % 3))
      }
      let unit = size.width / CGFloat(widths.reduce(0, +))
      var x: CGFloat = 0
      for (index, width) in widths.enumerated() {
        let w = CGFloat(width) * unit
        if index % 2 == 0 { context.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(Receipt.ink.opacity(0.78))) }
        x += w
      }
    }
  }
}

/// The paper under the text, from 160 pt above the receipt (blank paper hidden in the slot,
/// seen when the receipt is pulled down) to its bottom: a straight cut at `revealed` while
/// printing, then the torn zigzag edge (10 pt teeth, 7 pt deep).
private struct PaperSheet: Shape {
  let revealed: CGFloat?

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let top = rect.minY - 160
    path.move(to: CGPoint(x: 0, y: top))
    path.addLine(to: CGPoint(x: rect.maxX, y: top))
    if let revealed {
      path.addLine(to: CGPoint(x: rect.maxX, y: revealed))
      path.addLine(to: CGPoint(x: 0, y: revealed))
      path.closeSubpath()
      return path
    }
    let depth: CGFloat = 7, tooth: CGFloat = 10
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - depth))
    var x = rect.maxX
    var down = true
    while x > 0 {
      x = max(0, x - tooth / 2)
      path.addLine(to: CGPoint(x: x, y: down ? rect.maxY : rect.maxY - depth))
      down.toggle()
    }
    path.addLine(to: CGPoint(x: 0, y: rect.maxY - depth))
    path.closeSubpath()
    return path
  }
}
