import SwiftUI

struct PanelView: View {
  @ObservedObject var store: UsageStore
  let onOpenCodexBar: () -> Void
  let onQuit: () -> Void
  @AppStorage(ColorStyle.defaultsKey) private var style: ColorStyle = .standard
  @AppStorage(PanelMaterial.defaultsKey) private var material: PanelMaterial = .standard
  /// `--settings` or `--bill` (with `--open`) starts on that page, for screenshots.
  @State private var page: Page = PanelView.startPage
  private static let startPage: Page = CommandLine.arguments.contains("--settings") ? .settings
    : CommandLine.arguments.contains("--bill") ? .bill : .usage

  enum Page { case usage, settings, bill }

  static let width: CGFloat = 372
  static let radius: CGFloat = 20

  var body: some View {
    // The outgoing page (and below, the outgoing detail card) leaves at once instead of fading:
    // two stacked for a moment made the panel jump taller and back.
    ZStack(alignment: .top) {
      switch page {
      case .usage:
        usage.transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -8)), removal: .identity))
      case .settings:
        SettingsView(store: store, style: $style, material: $material, onBack: { go(.usage) }, onQuit: onQuit)
          .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 8)), removal: .identity))
      case .bill:
        BillView(store: store, onBack: { go(.usage) })
          .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 8)), removal: .identity))
      }
    }
    .frame(width: Self.width)
    .fixedSize(horizontal: false, vertical: true)
    .background(GeometryReader { proxy in Color.clear.preference(key: HeightKey.self, value: proxy.size.height) })
    .onPreferenceChange(HeightKey.self) { store.contentHeight = $0 }
    .background(PanelBackdrop())
    .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .circular).strokeBorder(Palette.edge, lineWidth: 0.5))
    .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .circular))
    .foregroundStyle(Palette.ink)
    .frame(maxHeight: .infinity, alignment: .top)
    .environment(\.colorStyle, style)
    .environment(\.panelMaterial, material == .liquid && PanelMaterial.liquidAvailable ? .liquid : .system)
    // Each opening starts on the usage page (except when launched with --settings or --bill).
    .onChange(of: store.openToken) { _, _ in if Self.startPage == .usage { page = .usage } }
    .onChange(of: store.billShortcut) { _, _ in if page != .bill { go(.bill) } }
  }

  private func go(_ target: Page) {
    withAnimation(Motion.swap) { page = target }
  }

  private var usage: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      sources
      if !store.measured.isEmpty {
        detail
          .padding(.horizontal, 12)
          .padding(.top, 8)
      }
      if let summary = store.costSummary {
        CostCard(summary: summary)
          .padding(.horizontal, 12)
          .padding(.top, 8)
      }
      if !store.failed.isEmpty { unmeasured }
      footer
    }
  }

  // MARK: Header

  private var header: some View {
    let headline = store.headline
    return HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 4) {
        Text("AI 用量").font(.system(size: 20, weight: .bold)).tracking(-0.4)
        HStack(spacing: 6) {
          if let color = Palette.level(headline.level) {
            Circle().fill(color).frame(width: 7, height: 7).shadow(color: color.opacity(0.8), radius: 4)
          }
          // One line: the full sentence if it fits, else the short one. A message with no short
          // form (an error) may take two lines.
          ViewThatFits(in: .horizontal) {
            Text(headline.text).lineLimit(1).fixedSize()
            Text(headline.short).lineLimit(headline.short == headline.text ? 2 : 1)
              .fixedSize(horizontal: false, vertical: true)
          }
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Palette.level(headline.level) ?? Palette.ink2)
          .help(headline.text)
        }
        .animation(Motion.quick, value: headline)
      }
      Spacer(minLength: 0)
      IconButton(systemName: "arrow.clockwise", help: "刷新（⌘R）", spinning: store.loading) { store.refresh(force: true) }
    }
    .padding(.leading, 20)
    .padding(.trailing, 12)
    .padding(.top, 16)
  }

  // MARK: Tubes

  private var sources: some View {
    Group {
      if store.measured.isEmpty {
        HStack(spacing: 6) {
          ForEach(0..<4, id: \.self) { _ in SkeletonCell() }
        }
      } else {
        SourceRow(store: store, width: Self.width - 28)
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 12)
    .padding(.bottom, 2)
  }

  // MARK: Detail

  /// The selected service's detail in a card as tall as the tallest service's, so switching
  /// services never changes the panel's height: only the card's content crossfades.
  private var detail: some View {
    let accent = store.selectedProvider.map { style.tint(for: $0.id).accent } ?? .clear
    return ZStack(alignment: .top) {
      // Every service's detail, laid out but not drawn, sets the height.
      ForEach(store.measured) { provider in
        DetailCard(provider: provider, replayToken: 0).hidden().accessibilityHidden(true)
      }
    }
    .overlay(alignment: .top) {
      if let provider = store.selectedProvider {
        DetailCard(provider: provider, replayToken: store.openToken)
          .id(provider.id)
          .transition(.opacity)
      }
    }
    .background {
      // 品牌色: a faint wash of the service's color from the top-left corner.
      if style.isBrand {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(LinearGradient(colors: [accent.opacity(0.1), .clear], startPoint: .topLeading, endPoint: UnitPoint(x: 0.6, y: 0.7)))
      }
    }
    .panelCard(radius: 14)
  }

  // MARK: Failed services

  private var unmeasured: some View {
    VStack(spacing: 2) {
      ForEach(store.failed) { provider in
        HStack(spacing: 10) {
          ProviderLogo(id: provider.id, size: 15).foregroundStyle(Palette.ink3)
          VStack(alignment: .leading, spacing: 1) {
            Text(provider.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink2)
            Text(Self.humanError(provider.error ?? ""))
              .font(.system(size: 11)).foregroundStyle(Palette.ink3).lineLimit(2).truncationMode(.tail)
              .fixedSize(horizontal: false, vertical: true)
              .help(provider.error ?? "")
          }
          Spacer(minLength: 0)
          let useCodexBar = store.mode == .codexBarApp && !(provider.id == "claude" && store.claudeFromClaudeCode)
          PillButton(title: useCodexBar ? "去 CodexBar" : "重试") {
            if useCodexBar { onOpenCodexBar() } else { store.refresh(force: true) }
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, 6)
  }

  static func humanError(_ message: String) -> String {
    let lower = message.lowercased()
    if lower.contains("timed out") || lower.contains("timeout") { return "探测超时，CodexBar 没在规定时间内拿到数据" }
    if ["session found", "log in", "cookie", "login", "unauthori", "sign in"].contains(where: lower.contains) {
      return "没找到登录状态，去网页登录一次或在 CodexBar 里加账号"
    }
    return message
  }

  // MARK: Footer

  private var footer: some View {
    HStack(spacing: 2) {
      TimelineView(.periodic(from: .now, by: 30)) { context in
        Text(footerText(now: context.date))
          .font(.system(size: 11.5))
          .foregroundStyle(Palette.ink3)
          .lineLimit(1)
          .help(footerHelp)
      }
      Spacer(minLength: 8)
      TextButton(title: "今日账单", help: "今天每个模型花了多少；里面可以换成昨天（⌘Y）、某一天、近 7 天或近 30 天") {
        store.showBill(.today)
        go(.bill)
      }
      TextButton(title: "CodexBar", help: "打开 CodexBar", action: onOpenCodexBar)
      TextButton(title: "设置", help: "配色、开机启动") { go(.settings) }
    }
    .padding(.leading, 20)
    .padding(.trailing, 12)
    .padding(.top, 10)
    .padding(.bottom, 12)
  }

  private var footerHelp: String {
    if store.selected == "claude", store.claudeFromClaudeCode {
      return store.selectedProvider?.cacheWarning ?? "额度来自 Claude Code，按 ⌘R 立即查询"
    }
    if case .unavailable(let reason) = store.mode { return reason }
    return store.mode.label
  }

  private func footerText(now: Date) -> String {
    if let p = store.selectedProvider, p.id == "claude", store.claudeFromClaudeCode, let at = p.updatedAt {
      return p.cacheWarning == nil ? "Claude Code · " + Format.time(at, now: now) : "Claude Code · 使用缓存"
    }
    if case .unavailable = store.mode { return store.mode.label }
    // The source (读取 CodexBar / 自己抓取) is in the tooltip: with three buttons beside it, the
    // line has room for the time only.
    guard let updatedAt = store.updatedAt else { return store.mode.label }
    return Format.ago(updatedAt, now: now)
  }
}

private struct HeightKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Keep gesture state local to the row so pointer motion does not republish quota or bill data.
private struct SourceRow: View {
  @ObservedObject var store: UsageStore
  let width: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @GestureState private var drag: TubeDrag?
  @GestureState private var heldList: [Provider]?
  @State private var inside = false

  var body: some View {
    // A provider may disappear briefly during a fetch. Keep the original slots until release.
    let list = heldList ?? store.measured
    let dense = list.count > 5
    let gap: CGFloat = dense ? 2 : 6
    let pitch = (width + gap) / CGFloat(max(1, list.count))
    return ZStack(alignment: .topLeading) {
      ForEach(Array(list.enumerated()), id: \.element.id) { index, provider in
        let lifted = drag?.start == index
        let slot = drag?.slot(for: index) ?? index
        let x = lifted ? (drag?.x ?? 0) : CGFloat(slot) * pitch
        SourceCell(provider: provider, index: index, selected: provider.id == store.selected,
                   replayToken: store.openToken, tubeHeight: dense ? 108 : 128) {
          withAnimation(Motion.swap) { store.select(provider.id) }
        }
        .frame(width: pitch - gap)
        .background {
          if lifted {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .fill(Palette.card)
              .shadow(color: .black.opacity(0.16), radius: 7, y: 3)
          }
        }
        .offset(x: x, y: lifted && !reduceMotion ? -3 : 0)
        .zIndex(lifted ? 1 : 0)
        .animation(lifted || reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.08), value: lifted ? nil : slot)
        .highPriorityGesture(reorder(index: index, list: list, pitch: pitch), including: list.count > 1 ? .all : .subviews)
        .accessibilityHint("左右拖动调整顺序")
        .accessibilityActions {
          if index > 0 {
            Button("向左移") { store.moveProvider(provider.id, to: index - 1, in: list.map(\.id)) }
          }
          if index + 1 < list.count {
            Button("向右移") { store.moveProvider(provider.id, to: index + 1, in: list.map(\.id)) }
          }
        }
      }
    }
    .frame(width: width, alignment: .leading)
    .onContinuousHover { phase in
      switch phase {
      case .active:
        inside = true
        if list.count > 1 { (drag == nil ? NSCursor.openHand : NSCursor.closedHand).set() }
      case .ended:
        inside = false
        NSCursor.arrow.set()
      }
    }
    .onChange(of: drag != nil) { _, active in
      if inside { (active ? NSCursor.closedHand : NSCursor.openHand).set() }
    }
    .onDisappear { if inside { NSCursor.arrow.set() } }
  }

  private func reorder(index: Int, list: [Provider], pitch: CGFloat) -> some Gesture {
    func position(_ value: DragGesture.Value) -> TubeDrag {
      TubeDrag(start: index, count: list.count, pitch: pitch, translation: value.translation.width)
    }
    return DragGesture(minimumDistance: 5, coordinateSpace: .global)
      .updating($heldList) { _, held, _ in if held == nil { held = list } }
      .updating($drag) { value, drag, _ in drag = position(value) }
      .onEnded { value in
        store.moveProvider(list[index].id, to: position(value).destination, in: list.map(\.id))
      }
  }
}

// MARK: - Source cell

struct SourceCell: View {
  let provider: Provider
  let index: Int
  let selected: Bool
  let replayToken: Int
  let tubeHeight: CGFloat
  let onSelect: () -> Void
  @Environment(\.colorStyle) private var style
  @State private var hovered = false

  var body: some View {
    let window = provider.binding
    let remaining = window?.remaining ?? 0
    let mark = window.flatMap { $0.idle ? nil : $0.expected.map { (100 - $0) / 100 } }
    Button(action: onSelect) {
      VStack(spacing: 0) {
        HStack(alignment: .lastTextBaseline, spacing: 1) {
          CountUpText(value: Format.percent(remaining), font: Typeface.number(24), replayToken: replayToken, delay: Double(index) * 0.06)
          Text("%").font(Typeface.number(13)).foregroundStyle(Palette.ink3)
        }
        .frame(height: 26, alignment: .bottom)
        TubeView(fill: remaining / 100, level: provider.level, provider: provider.id, mark: mark, selected: selected, hovered: hovered,
                 index: index, replayToken: replayToken, height: tubeHeight)
          .padding(.top, 9)
          .padding(.bottom, 10)
        ProviderLogo(id: provider.id, size: 16)
          .foregroundStyle(style.isBrand ? style.tint(for: provider.id).accent : Palette.ink)
          .padding(.bottom, 5)
        // Laid out at the selected weight always, so selecting does not reflow the label.
        Text(provider.name)
          .font(.system(size: 12, weight: .semibold))
          .lineLimit(1)
          .hidden()
          .overlay {
            Text(provider.name)
              .font(.system(size: 12, weight: selected ? .semibold : .regular))
              .foregroundStyle(selected ? Palette.ink : Palette.ink2)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        // Every column keeps this line, with or without a plan, so the countdowns stay level.
        Text(provider.displayPlan.map(ProviderNames.shortPlan) ?? " ")
          .font(.system(size: 10.5, weight: .medium))
          .foregroundStyle(Palette.ink3)
          .lineLimit(1)
          .minimumScaleFactor(0.85)
          .padding(.horizontal, 2)
          .padding(.top, 1)
        Text(window?.resetsAt.map { Format.countdownShort($0.timeIntervalSinceNow) } ?? "—")
          .font(Typeface.number(14))
          .foregroundStyle(Palette.level(provider.level) ?? Palette.ink3)
          .padding(.top, 2)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 6)
      .contentShape(Rectangle())
      .offset(y: hovered ? -1 : 0)
    }
    .buttonStyle(PressScaleStyle())
    .onHover { inside in withAnimation(Motion.hover) { hovered = inside } }
    .help(helpText(window) + "\n左右拖动调整顺序")
    .accessibilityLabel("\(provider.name)\(provider.displayPlan.map { " " + $0 } ?? "")，剩 \(Format.percent(remaining))%")
  }

  private func helpText(_ window: QuotaWindow?) -> String {
    guard let window else { return provider.name }
    var text = "\(provider.name) · \(window.label) 剩 \(Format.percent(window.remaining))%"
    if let reset = window.resetsAt { text += " · \(Format.time(reset)) 重置" }
    if let warning = provider.cacheWarning, let at = provider.updatedAt {
      text += "\n\(warning) · 缓存于 \(Format.time(at))"
    }
    return text
  }
}

private struct SkeletonCell: View {
  @State private var pulse = false

  var body: some View {
    VStack(spacing: 0) {
      Color.clear.frame(height: 26)
      RoundedRectangle(cornerRadius: 13, style: .circular)
        .fill(Palette.ink5)
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.ink4, lineWidth: 0.5))
        .frame(maxWidth: 44)
        .frame(height: 128)
        .opacity(pulse ? 0.5 : 1)
        .padding(.top, 9)
      Color.clear.frame(height: 74)
    }
    .frame(maxWidth: .infinity)
    .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
  }
}

// MARK: - Detail

/// One service's detail: its windows and facts. The card around it is drawn by PanelView.detail.
struct DetailCard: View {
  let provider: Provider
  let replayToken: Int
  @Environment(\.colorStyle) private var style

  var body: some View {
    let accent = style.tint(for: provider.id).accent
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        ProviderLogo(id: provider.id, size: 16)
          .foregroundStyle(style.isBrand ? accent : Palette.ink)
        Text(provider.name).font(.system(size: 14, weight: .semibold))
        if let plan = provider.displayPlan {
          Text(plan)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(Palette.ink4, lineWidth: 0.5))
        }
        Spacer(minLength: 0)
        if let warning = provider.cacheWarning, let at = provider.updatedAt {
          Text("缓存 · \(Format.time(at))")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.level(.warn) ?? Palette.ink2)
            .help(warning)
        }
      }
      .padding(.bottom, 4)
      ForEach(Array(provider.windows.enumerated()), id: \.element.id) { index, window in
        if index > 0 { Rectangle().fill(Palette.line).frame(height: 0.5) }
        WindowRow(window: window, provider: provider.id, replayToken: replayToken)
      }
      if !provider.facts.isEmpty {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
          ForEach(provider.facts) { fact in FactTile(fact: fact) }
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 12)
    .padding(.bottom, 4)
  }
}

// MARK: - Cost

/// Every service's token use priced at API list prices: today, the last 30 days, and each
/// service's share of the 30 days. An estimate of API spend, not what the subscriptions bill.
struct CostCard: View {
  let summary: UsageStore.CostSummary
  @Environment(\.colorStyle) private var style

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 14) {
        amount("今天", summary.today)
        amount("30 天", summary.month)
        Spacer(minLength: 0)
        Text("按 API 价估算")
          .font(.system(size: 11))
          .foregroundStyle(Palette.ink3)
      }
      if summary.month > 0 {
        shareBar
        legend
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .panelCard(radius: 14)
    .help("CodexBar 从本地会话日志统计 token，再按各模型的 API 价格算出的估计值；订阅不是这样收费的，不是实际扣款。")
  }

  private func amount(_ label: String, _ value: Double) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) {
      Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.ink3)
      Text(Format.money(value, code: "USD")).font(Typeface.number(20).monospacedDigit())
    }
  }

  /// One segment per priced service, sized by its share of the 30-day cost.
  private var shareBar: some View {
    GeometryReader { proxy in
      let gaps = CGFloat(max(0, summary.shares.count - 1)) * 2
      HStack(spacing: 2) {
        ForEach(summary.shares) { share in
          let tint = style.tint(for: share.id)
          Capsule()
            .fill(LinearGradient(colors: [tint.top, tint.bottom], startPoint: .leading, endPoint: .trailing))
            .frame(width: max(3, (proxy.size.width - gaps) * share.cost / summary.month))
        }
      }
    }
    .frame(height: 6)
  }

  /// Two services per row, so names and amounts are never cut short; services without a price
  /// (Grok) come last, with their token count.
  private var legend: some View {
    let cells: [LegendCell] = summary.shares.map { LegendCell(id: $0.id, name: $0.name, value: Format.money($0.cost, code: "USD"), priced: true) }
      + summary.unpriced.map { LegendCell(id: $0.name, name: $0.name, value: "\(Format.tokens($0.tokens)) 未计价", priced: false) }
    let rows = stride(from: 0, to: cells.count, by: 2).map { Array(cells[$0..<min($0 + 2, cells.count)]) }
    return Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
      ForEach(rows.indices, id: \.self) { index in
        GridRow {
          ForEach(rows[index]) { legendCell($0) }
          if rows[index].count == 1 { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
        }
      }
    }
    .font(.system(size: 11))
    .monospacedDigit()
    .lineLimit(1)
    .help("近 30 天各服务的估算花费")
  }

  private struct LegendCell: Identifiable {
    let id: String
    let name: String
    let value: String
    let priced: Bool
  }

  private func legendCell(_ cell: LegendCell) -> some View {
    HStack(spacing: 5) {
      Circle()
        .fill(cell.priced ? style.tint(for: cell.id).bottom : Palette.ink4)
        .frame(width: 6, height: 6)
      Text(cell.name).foregroundStyle(Palette.ink2)
      Spacer(minLength: 6)
      Text(cell.value)
        .fontWeight(cell.priced ? .semibold : .regular)
        .foregroundStyle(cell.priced ? Palette.ink2 : Palette.ink3)
    }
    .frame(maxWidth: .infinity)
    .help(cell.priced ? "" : "\(cell.name) 近 30 天 \(cell.value.replacingOccurrences(of: " 未计价", with: "")) tokens，没有它的公开价")
  }
}

struct WindowRow: View {
  let window: QuotaWindow
  let provider: String
  let replayToken: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorStyle) private var style
  @State private var grown = true

  var body: some View {
    let level = window.level
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(window.label)
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(window.idle ? Palette.ink3 : Palette.ink)
        if let pace = window.pace {
          let color = Palette.pace(pace.tone, good: style.tint(for: provider).accent)
          Text(pace.text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .background(Capsule().fill(pace.tone == .neutral ? Palette.ink5 : color.opacity(0.14)))
        }
        Spacer(minLength: 0)
        HStack(alignment: .firstTextBaseline, spacing: 1) {
          Text("剩").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.ink3).padding(.trailing, 2)
          Text(String(Format.percent(window.remaining))).font(Typeface.number(20).monospacedDigit())
            .foregroundStyle(Palette.level(level) ?? (window.idle ? Palette.ink3 : Palette.ink))
          Text("%").font(Typeface.number(12)).foregroundStyle(Palette.ink3)
        }
      }
      // The pace tick is 12 pt tall on a 6 pt bar, so it reaches 3 pt past each edge: the gap
      // below leaves room for it before the caption.
      bar(level: level)
        .padding(.top, 8)
        .padding(.bottom, 10)
      HStack(spacing: 10) {
        leftMeta
        Spacer(minLength: 0)
        rightMeta
      }
      .font(.system(size: 11.5))
      .foregroundStyle(Palette.ink3)
      .monospacedDigit()
      .lineLimit(1)
    }
    .padding(.vertical, 8)
    .onAppear(perform: replay)
    .onChange(of: replayToken) { _, _ in replay() }
  }

  private func bar(level: Level) -> some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(Palette.ink5)
        Capsule()
          .fill(LinearGradient(colors: style.liquid(provider, level).reversed(), startPoint: .leading, endPoint: .trailing))
          .frame(width: max(0, width * window.remaining / 100) * (grown ? 1 : 0.001))
        if let expected = window.expected, !window.idle {
          RoundedRectangle(cornerRadius: 1)
            .fill(Palette.ink2)
            .frame(width: 2, height: 12)
            .offset(x: width * (100 - expected) / 100 - 1)
            .help("按时间平均着用，此刻应剩 \(Format.percent(100 - expected))%")
        }
      }
    }
    .frame(height: 6)
  }

  @ViewBuilder private var leftMeta: some View {
    if window.idle {
      Text("还没开始用")
    } else if let runsOut = window.runsOutAt {
      Text("照这速度 ") + Text(Format.time(runsOut)).fontWeight(.semibold).foregroundColor(Palette.ink2) + Text(" 用完")
    } else if let expected = window.expected {
      Text("已用 \(Format.percent(window.used))% · 时间已过 \(Format.percent(expected))%")
    } else {
      Text("已用 \(Format.percent(window.used))%")
    }
  }

  /// "12/10 15:27 重置 · 5 天 0 小时后", or without the countdown when the row is too narrow.
  @ViewBuilder private var rightMeta: some View {
    if let reset = window.resetsAt {
      let time = Text(Format.time(reset)).fontWeight(.semibold).foregroundColor(Palette.ink2)
      ViewThatFits(in: .horizontal) {
        time + Text(" 重置 · \(Format.countdownLong(reset.timeIntervalSinceNow))后")
        time + Text(" 重置")
      }
      .help("\(Format.countdownLong(reset.timeIntervalSinceNow))后重置")
    }
  }

  private func replay() {
    guard !reduceMotion else { grown = true; return }
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { grown = false }
    DispatchQueue.main.async { withAnimation(Motion.liquid) { grown = true } }
  }
}

private struct FactTile: View {
  let fact: Fact

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(fact.label).font(.system(size: 11)).foregroundStyle(Palette.ink3).lineLimit(1)
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(fact.value).font(Typeface.number(19).monospacedDigit())
        if !fact.unit.isEmpty { Text(fact.unit).font(.system(size: 11)).foregroundStyle(Palette.ink3) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .panelCard(radius: 10, fill: Palette.ink5, stroke: false)
    .help(fact.help)
  }
}

// MARK: - Shared pieces

struct ProviderLogo: View {
  let id: String
  var size: CGFloat = 15

  var body: some View {
    if let image = AppResources.icon(id) {
      Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high).frame(width: size, height: size)
    } else {
      Text(id.prefix(1).uppercased())
        .font(.system(size: size * 0.62, weight: .heavy))
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1.2))
    }
  }
}

/// Warm tint over the popover material with a faint glow in the top-left corner (Cindy's is
/// orange; a theme palette tints it with its own color).
struct PanelBackdrop: View {
  @Environment(\.colorStyle) private var style
  @Environment(\.panelMaterial) private var material

  var body: some View {
    ZStack {
      // Liquid Glass shows what is behind it; the warm tint would turn it back into frosted glass.
      Palette.panelTint.opacity(material == .liquid ? 0.25 : 1)
      RadialGradient(colors: [style.glow, .clear], center: .topLeading, startRadius: 0, endRadius: 240)
      RadialGradient(colors: [Palette.panelGlow2, .clear], center: UnitPoint(x: 1, y: 0.18), startRadius: 0, endRadius: 220)
    }
    .allowsHitTesting(false)
  }
}

struct PressScaleStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
  }
}

struct IconButton: View {
  let systemName: String
  let help: String
  var spinning = false
  let action: () -> Void
  @State private var hovered = false
  @State private var angle: Double = 0
  @State private var active = false
  @State private var turning = false

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 13, weight: .semibold))
        .rotationEffect(.degrees(angle))
        .foregroundStyle(hovered ? Palette.ink : Palette.ink2)
        .frame(width: 30, height: 30)
        .background(Circle().fill(hovered ? Palette.ink5 : .clear))
        .contentShape(Circle())
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovered = $0 }
    .help(help)
    .onAppear { active = spinning; if spinning { spin() } }
    .onChange(of: spinning) { _, on in
      active = on
      if on { spin() }
    }
  }

  /// One turn at a time while `active`. State, not the `spinning` property: a closure keeps the
  /// copy of this view it was made in, whose `spinning` never turns false, so it spun forever.
  private func spin() {
    guard !turning else { return }
    turning = true
    withAnimation(.timingCurve(0.4, 0.1, 0.3, 1, duration: 0.9)) { angle += 360 }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
      turning = false
      if active { spin() }
    }
  }
}

struct PillButton: View {
  let title: String
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(hovered ? Palette.ink : Palette.ink2)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(Capsule().fill(hovered ? Palette.ink5 : .clear))
        .overlay(Capsule().strokeBorder(Palette.ink4, lineWidth: 0.5))
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovered = $0 }
  }
}

struct TextButton: View {
  let title: String
  var help: String = ""
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 12))
        .foregroundStyle(hovered ? Palette.ink : Palette.ink2)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovered ? Palette.ink5 : .clear))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(help)
  }
}
