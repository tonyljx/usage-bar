import AppKit
import Foundation

@MainActor
final class UsageStore: ObservableObject {
  static let refreshInterval: TimeInterval = 5 * 60

  @Published private(set) var providers: [Provider] = []
  @Published private(set) var mode: DataMode = .unavailable("还没读取")
  @Published private(set) var updatedAt: Date?
  var loading: Bool { inFlight != nil || claudeQuery != nil }
  /// The service shown in the detail card and in the menu bar.
  @Published private(set) var selected: String?
  /// Bumped each time the panel opens, to replay the rise, slosh and count-up.
  @Published var openToken = 0
  /// Natural height of the panel content, reported by SwiftUI for the window size.
  @Published var contentHeight: CGFloat = 0
  /// The bill on the bill page, for `billScope`. Nil until the first cost scan.
  @Published private(set) var bill: Bill?
  /// Which bill that is; `showBill` changes it.
  /// (`--bill yesterday`, `--bill 30`: start on that one, for screenshots.)
  @Published private(set) var billScope: BillScope = {
    let args = CommandLine.arguments
    return args.firstIndex(of: "--bill").flatMap { args.dropFirst($0 + 1).first }.flatMap { BillScope(argument: $0) } ?? .today
  }()
  /// Every day the calendar offers, from the last scan.
  @Published private(set) var billDays: [Bill.Day] = []
  /// The bill page's calendar is open. Here rather than in the view: Esc closes it first.
  @Published var billCalendarOpen = false
  /// Bumped by ⌘Y, for the panel to turn to the bill page.
  @Published private(set) var billShortcut = 0
  @Published private(set) var billLoading = false

  private let serve = ServeRunner()
  private var refreshTimer: Timer?
  private var watchTimer: Timer?
  private var snapshotSeen: Date = .distantPast
  @Published private var inFlight: Task<Void, Never>?
  @Published private var claudeQuery: Task<Void, Never>?
  private var claude = ClaudeQuota()
  private let claudePath = ClaudeCLI.path()
  private var claudeFiles: [Date] = []
  private var readingClaude = false
  private var pendingClaudeRefresh = false
  private var claudeInWidget: Bool?
  private var upstream: [Provider] = []
  var claudeFromClaudeCode: Bool { claudePath != nil || claude.account != nil }
  /// Plans typed in 设置 › 订阅套餐, by service id. Antigravity's starts as Ultra: no source reports it.
  @Published private(set) var planOverrides: [String: String] = {
    UserDefaults.standard.dictionary(forKey: UsageStore.planOverridesKey) as? [String: String] ?? ["antigravity": "Ultra"]
  }()
  private static let planOverridesKey = "planOverrides"

  /// An empty text clears the override, so the reported plan shows again.
  func setPlanOverride(_ text: String, for id: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { planOverrides[id] = nil } else { planOverrides[id] = trimmed }
    UserDefaults.standard.set(planOverrides, forKey: Self.planOverridesKey)
    publish()
  }
  private static let cacheDir: URL = {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("UsageBar")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }()
  private static let cacheURL = cacheDir.appendingPathComponent("serve-last.json")
  /// The last `agy usage --json` that parsed, shown at launch until the first refresh.
  private static let agyCacheURL = cacheDir.appendingPathComponent("agy-last.json")
  private var agyLast: (provider: Provider, at: Date)?
  /// Antigravity's token cost from its conversation databases, priced with LiteLLM's table.
  private var antigravityCost: TokenCost?
  /// Claude and Codex cost from `codexbar cost` (local logs), for when nothing else carries it.
  private var localCosts: [String: TokenCost] = [:]
  private var costTask: Task<Void, Never>?
  private var billTimer: Timer?
  private var panelOpen = false
  private var billVisible = false
  private var billBook: BillBook?
  private var billCountedAt: Date = .distantPast
  /// While the bill is on screen it is rebuilt this often, with fresh log scans.
  static let billInterval: TimeInterval = 60

  @Published private var providerOrder = ProviderOrder(UserDefaults.standard.stringArray(forKey: ProviderOrder.key) ?? [])
  var measured: [Provider] { providerOrder.arranged(providers.filter(\.measured)) }

  func moveProvider(_ id: String, to index: Int, in visible: [String]) {
    let next = providerOrder.moving(id, to: index, in: visible)
    guard next != providerOrder else { return }
    providerOrder = next
    UserDefaults.standard.set(next.ids, forKey: ProviderOrder.key)
  }

  var failed: [Provider] { providers.filter { !$0.measured } }
  var tightest: Provider? { measured.min { ($0.binding?.remaining ?? 100) < ($1.binding?.remaining ?? 100) } }
  var selectedProvider: Provider? { measured.first { $0.id == selected } }

  /// The service the user last picked, kept across launches. Only a tap changes it, so a service
  /// that is briefly missing (still loading, or failing) does not lose the choice.
  private static let pickedKey = "selectedProvider"
  private var picked = UserDefaults.standard.string(forKey: UsageStore.pickedKey)

  func select(_ id: String) {
    picked = id
    UserDefaults.standard.set(id, forKey: Self.pickedKey)
    selected = id
  }

  func start() {
    claudeFiles = Self.claudeFileDates()
    claude.update(ClaudeLocalUsage.read(), now: Date())
    publish()
    loadServeCache()
    refresh(force: false)
    refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh(force: false) }
    }
    // Check the local files and the Claude TTL independently of CodexBar's refresh schedule.
    watchTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.watch() }
    }
    let center = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == CodexBarApp.bundleID else { return }
        // Give CodexBar a moment to start (or to be gone) before switching sources.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.refresh(force: false) }
      }
    }
  }

  func shutdown() {
    serve.stop()
  }

  func panelClosed() {
    panelOpen = false
    setBillVisible(false)
  }

  // MARK: Bill

  /// Turns the bill page to another day or summary. The last scan already holds it; one that
  /// includes today is recounted if that scan is older than a minute.
  func showBill(_ scope: BillScope) {
    billCalendarOpen = false
    guard scope != billScope else { return }
    billScope = scope
    bill = billBook?.bill(for: scope)
    if billVisible, scope.includesToday, Date().timeIntervalSince(billCountedAt) > Self.billInterval { refreshCosts(fresh: true) }
  }

  /// ⌘Y: yesterday's bill from any page, or back to today's when it is already on screen.
  func toggleYesterday() {
    let yesterday = BillScope.yesterday()
    showBill(billVisible && billScope == yesterday ? .today : yesterday)
    billShortcut += 1
  }

  /// The bill page is on screen: rebuild it now with fresh scans, then every minute until it leaves
  /// (a past day is over, so it is left alone).
  func setBillVisible(_ visible: Bool) {
    billVisible = visible
    billCalendarOpen = false
    billTimer?.invalidate()
    billTimer = nil
    guard visible else { return }
    refreshCosts(fresh: true)
    billTimer = Timer.scheduledTimer(withTimeInterval: Self.billInterval, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.billVisible, self.panelOpen, self.billScope.includesToday else { return }
        self.refreshCosts(fresh: true)
      }
    }
  }

  /// Token cost of every service: `codexbar cost` for Claude and Codex (local logs; `fresh`
  /// rescans them instead of taking CodexBar's cached scan), Antigravity's databases, and the
  /// LiteLLM price table (checked with GitHub when older than its five-minute CDN lifetime).
  /// Runs beside the quota refresh, so a slow first scan never holds up the tubes.
  func refreshCosts(fresh: Bool) {
    guard costTask == nil else { return }
    if fresh, billVisible { billLoading = true }
    costTask = Task { [weak self] in
      guard let self else { return }
      defer { self.costTask = nil; self.billLoading = false }
      let monthStart = BillBook.day(1 - BillBook.length, from: Date())
      async let tableValue = PriceBook.shared.current(maxAge: fresh ? Self.billInterval : PriceBook.minimumInterval)
      async let callsValue = AntigravityLedger.shared.calls(since: monthStart)
      async let reportValue: Data? = {
        guard let cli = CodexBarApp.cliPath() else { return nil }
        return await CodexBarCLI.costReport(cli: cli, refresh: fresh)
      }()
      let table = await tableValue, calls = await callsValue, report = await reportValue
      let checkedAt = await PriceBook.shared.checkedAt
      self.antigravityCost = AgyCall.cost(calls, prices: table)
      // A rescanned report is newer than the snapshot's figures, so it replaces them until the
      // next one; CodexBar's cached answer only fills in where nothing else has a cost (serve).
      if let report, fresh || self.mode != .codexBarApp { self.localCosts = CodexBarParsing.tokenCosts(fromCLI: report) }
      // A month of calls to price: off the main thread, which may be printing.
      let book = await Task.detached {
        BillBook(report: report, antigravity: calls, prices: table, pricesCheckedAt: checkedAt)
      }.value
      self.billBook = book
      self.billDays = book.days
      self.billCountedAt = Date()
      self.bill = book.bill(for: self.billScope)
      self.publish()
    }
  }

  /// 设置 › 账单计价 changed: price everything again, after any count that began with the old setting.
  func repriceCosts() {
    Task {
      await costTask?.value
      refreshCosts(fresh: false)
    }
  }

  /// Called when the panel opens: replays motion, and refreshes if the data is older than the interval.
  func panelOpened() {
    openToken += 1
    panelOpen = true
    if let updatedAt, Date().timeIntervalSince(updatedAt) < Self.refreshInterval { return }
    refresh(force: false)
  }

  func refresh(force: Bool) {
    refreshClaude(force: force)
    guard inFlight == nil else { return }
    inFlight = Task { [weak self] in
      guard let self else { return }
      defer { self.inFlight = nil }
      if CodexBarApp.isRunning {
        if self.mode != .codexBarApp { self.serve.stop() }
        self.mode = .codexBarApp
        await self.readSnapshot(force: force)
        // If the widget is inaccessible, Claude can still refresh independently.
        if case .unavailable = self.mode, self.claudeInWidget == nil {
          self.claudeInWidget = false
          self.refreshClaude(force: false)
        }
      } else {
        self.claudeInWidget = nil
        await self.fetchFromServe(force: force)
      }
      // The usage payloads carry no Antigravity cost (and serve's none at all): it comes from
      // the local logs and databases.
      // Always a rescan (local logs only, about 5 s), so the card and the bill agree.
      self.refreshCosts(fresh: true)
    }
  }

  // MARK: Claude Code

  private static func claudeFileDates() -> [Date] {
    [ClaudeLocalUsage.statusLineURL, ClaudeLocalUsage.claudeJSONURL].map(CodexBarApp.modified)
  }

  /// Separate from inFlight: a slow unrelated service must not delay a manual Claude refresh.
  private func refreshClaude(force: Bool) {
    guard claudeQuery == nil else { return }
    if readingClaude {
      if force { pendingClaudeRefresh = true }
      return
    }
    readingClaude = true
    claudeFiles = Self.claudeFileDates()
    Task { [weak self] in
      let local = await Task.detached(priority: .utility) { ClaudeLocalUsage.read() }.value
      guard let self else { return }
      self.readingClaude = false
      let manual = force || self.pendingClaudeRefresh
      self.pendingClaudeRefresh = false
      self.claude.update(local, now: Date())
      self.publish()
      // Don't start a second automatic probe when the running CodexBar already polls Claude.
      guard let path = self.claudePath, manual || self.claude.account != nil,
            manual || !CodexBarApp.isRunning || self.claudeInWidget == false,
            self.claude.begin(force: manual, now: Date()) else { return }
      let login = self.claude.account
      self.claudeQuery = Task { [weak self] in
        let (result, latest) = await Task.detached(priority: .utility) {
          let result = Result { try ClaudeCLI.query(path: path, email: login?.email) }
          return (result, ClaudeLocalUsage.read())
        }.value
        guard let self else { return }
        self.claude.update(latest, now: Date())
        self.claude.finish(result, for: login, now: Date())
        self.claudeQuery = nil
        self.publish()
      }
    }
  }

  private func watch() {
    let due = claudePath != nil && claude.account != nil && claudeInWidget != true && claude.due(at: Date())
    if Self.claudeFileDates() != claudeFiles || due {
      refreshClaude(force: false)
    }
    if CodexBarApp.isRunning != (mode == .codexBarApp) { refresh(force: false); return }
    guard mode == .codexBarApp, inFlight == nil else { return }
    let seen = snapshotSeen
    Task { [weak self] in
      let changed = await BlockingRead.run { CodexBarApp.snapshotURL().map { CodexBarApp.modified($0) > seen } ?? false }
      if changed == true { self?.refresh(force: false) }
    }
  }

  private func readSnapshot(force: Bool = false) async {
    let read: Result<(Data, Date), Error>?? = await BlockingRead.run {
      guard let url = CodexBarApp.snapshotURL() else { return nil }
      return Result { (try Data(contentsOf: url), CodexBarApp.modified(url)) }
    }
    guard let result = read else {
      mode = .unavailable("在等你允许读取 CodexBar 的数据（屏幕上的系统弹窗点「允许」）")
      return
    }
    switch result {
    case nil:
      mode = .unavailable("CodexBar 在运行，但没读到它的数据文件（需要在弹窗里允许访问）")
    case .success(let (data, modified)):
      do {
        let snapshot = try CodexBarParsing.snapshot(from: data)
        snapshotSeen = modified
        let wasEnabled = claudeInWidget
        claudeInWidget = snapshot.providers.contains { $0.id == "claude" }
        if wasEnabled != false && claudeInWidget == false { refreshClaude(force: false) }
        apply(snapshot.providers, at: snapshot.generatedAt ?? modified)
        // Antigravity is off in CodexBar, so agy is its one fetcher. If it is switched back on in
        // CodexBar, CodexBar fetches it and agy is not asked.
        if !snapshot.providers.contains(where: { $0.id == "antigravity" }), let agy = await antigravity(force: force) {
          apply(inserting(agy, into: upstream), at: updatedAt ?? Date())
        }
      } catch {
        mode = .unavailable("CodexBar 的数据格式不认识：\(error.localizedDescription)")
      }
    case .failure(let error):
      mode = .unavailable("读不了 CodexBar 的数据文件：\(error.localizedDescription)")
    }
  }

  private func fetchFromServe(force: Bool) async {
    guard let cli = CodexBarApp.cliPath() else {
      mode = .unavailable("找不到 codexbar 命令，请先安装 CodexBar")
      return
    }
    do {
      try await serve.ensureRunning(cli: cli)
      mode = .serve
      // Antigravity comes from agy whenever agy is installed, whatever its switch in CodexBar says:
      // serve fetches only what it is asked for, so it then never fetches Antigravity.
      let hasAgy = AgyCLI.path() != nil
      let ids = try await CodexBarCLI.providers(cli: cli)
        .filter { ($0.enabled || ($0.id == "antigravity" && hasAgy)) && !($0.id == "claude" && claudeFromClaudeCode) }
        .map(\.id)
      if ids.isEmpty { apply([], at: Date()) }
      var raw: [Any] = []
      var fresh: [Provider] = []
      for id in ids {
        // CodexBar opened meanwhile: stop here, it takes over the fetching.
        if CodexBarApp.isRunning { refreshSoon(); return }
        if id == "antigravity", hasAgy {
          if let agy = await antigravity(force: force) { fresh.append(agy) }
          apply(merge(fresh, keepingOrderOf: ids), at: Date())
          continue
        }
        do {
          let data = try await serve.usage(provider: id, force: force)
          let entries = (try JSONSerialization.jsonObject(with: data) as? [Any]) ?? []
          raw += entries
          fresh += try CodexBarParsing.providers(fromCLI: data)
        } catch {
          var failed = upstream.first { $0.id == id } ?? Provider(id: id, name: ProviderNames.name(id))
          if !failed.measured { failed.error = error.localizedDescription }
          fresh.append(failed)
        }
        // Show each service as soon as it arrives.
        apply(merge(fresh, keepingOrderOf: ids), at: Date())
      }
      if let data = try? JSONSerialization.data(withJSONObject: raw) { try? data.write(to: Self.cacheURL) }
    } catch {
      mode = .unavailable(error.localizedDescription)
    }
  }

  private func refreshSoon() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh(force: false) }
  }

  /// New results first, then the previous ones for services not fetched yet in this round.
  private func merge(_ fresh: [Provider], keepingOrderOf ids: [String]) -> [Provider] {
    ids.compactMap { id in fresh.first { $0.id == id } ?? upstream.first { $0.id == id } }
  }

  private func loadServeCache() {
    if let data = try? Data(contentsOf: Self.agyCacheURL), let agy = try? CodexBarParsing.antigravity(fromAgy: data), agy.measured {
      agyLast = (agy, CodexBarApp.modified(Self.agyCacheURL))
    }
    guard !CodexBarApp.isRunning, let data = try? Data(contentsOf: Self.cacheURL),
          var cached = try? CodexBarParsing.providers(fromCLI: data), !cached.isEmpty else { return }
    if let agy = agyLast?.provider, !cached.contains(where: { $0.id == "antigravity" }) { cached = inserting(agy, into: cached) }
    apply(cached, at: CodexBarApp.modified(Self.cacheURL))
  }

  /// Antigravity from `agy usage`, at most once per refresh interval unless forced. A failed query
  /// keeps the last good numbers; with none, it returns the service with its error. Nil without agy.
  private func antigravity(force: Bool) async -> Provider? {
    guard let cli = AgyCLI.path() else { return nil }
    if !force, let last = agyLast, Date().timeIntervalSince(last.at) < Self.refreshInterval - 15 { return last.provider }
    do {
      let data = try await AgyCLI.usage(cli: cli)
      let provider = try CodexBarParsing.antigravity(fromAgy: data)
      guard provider.measured else { return agyLast?.provider ?? provider }
      agyLast = (provider, Date())
      try? data.write(to: Self.agyCacheURL)
      return provider
    } catch {
      if let last = agyLast { return last.provider }
      var failed = Provider(id: "antigravity", name: ProviderNames.name("antigravity"))
      failed.error = error.localizedDescription
      return failed
    }
  }

  /// Puts Antigravity right after the last measured service, replacing any copy. Failing services
  /// are listed apart, so where they sit does not matter.
  private func inserting(_ provider: Provider, into list: [Provider]) -> [Provider] {
    var list = list.filter { $0.id != provider.id }
    list.insert(provider, at: list.lastIndex { $0.measured }.map { $0 + 1 } ?? list.endIndex)
    return list
  }

  private func apply(_ list: [Provider], at date: Date) {
    upstream = list
    updatedAt = date
    publish()
  }

  private func publish() {
    providers = claude.applying(to: upstream, now: Date(), hasCLI: claudePath != nil).map { provider in
      var provider = provider
      // The snapshot carries Claude's and Codex's cost; serve's payload does not.
      if let local = localCosts[provider.id] { provider.tokenCost = local }
      if provider.id == "antigravity" { provider.tokenCost = antigravityCost }
      provider.planOverride = planOverrides[provider.id]
      return provider
    }
    if let picked, measured.contains(where: { $0.id == picked }) {
      selected = picked
    } else if !measured.contains(where: { $0.id == selected }) {
      selected = tightest?.id
    }
  }

  // MARK: Cost

  struct CostShare: Identifiable, Equatable {
    let id: String
    let name: String
    let cost: Double
  }

  /// Every service's token cost added up, at API list prices.
  struct CostSummary: Equatable {
    var today: Double = 0
    var month: Double = 0
    var monthTokens: Double = 0
    /// Priced services, largest 30-day cost first.
    var shares: [CostShare] = []
    /// Services with tokens but no price, e.g. Grok.
    var unpriced: [(name: String, tokens: Double)] = []

    static func == (a: CostSummary, b: CostSummary) -> Bool {
      a.today == b.today && a.month == b.month && a.shares == b.shares && a.unpriced.map(\.name) == b.unpriced.map(\.name)
    }
  }

  var costSummary: CostSummary? {
    var summary = CostSummary()
    for provider in providers {
      guard let cost = provider.tokenCost else { continue }
      summary.monthTokens += cost.monthTokens
      if cost.todayCost == nil && cost.monthCost == nil {
        summary.unpriced.append((provider.name, max(cost.monthTokens, cost.todayTokens)))
        continue
      }
      summary.today += cost.todayCost ?? 0
      summary.month += cost.monthCost ?? 0
      if let month = cost.monthCost, month > 0 { summary.shares.append(CostShare(id: provider.id, name: provider.name, cost: month)) }
    }
    // Antigravity's databases are read even when agy is missing and there is no tube for it.
    if !providers.contains(where: { $0.id == "antigravity" }), let cost = antigravityCost {
      summary.monthTokens += cost.monthTokens
      summary.today += cost.todayCost ?? 0
      summary.month += cost.monthCost ?? 0
      if let month = cost.monthCost, month > 0 {
        summary.shares.append(CostShare(id: "antigravity", name: ProviderNames.name("antigravity"), cost: month))
      }
    }
    summary.shares.sort { $0.cost > $1.cost }
    return summary.shares.isEmpty && summary.today == 0 ? nil : summary
  }

  // MARK: Headline

  /// `text` is the full sentence (also the tooltip); `short` is what the header shows when the
  /// full one does not fit on one line.
  struct Headline: Equatable {
    let text: String
    var short: String
    let level: Level

    init(text: String, short: String? = nil, level: Level) {
      self.text = text
      self.short = short ?? text
      self.level = level
    }
  }

  var headline: Headline {
    guard !measured.isEmpty else {
      if case .unavailable(let reason) = mode { return Headline(text: reason, level: .warn) }
      return Headline(text: loading ? "正在从 CodexBar 读取…" : "还没有可显示的额度", level: .ok)
    }
    let urgent = measured.flatMap { p in p.windows.map { (p, $0) } }
      .filter { $0.1.level != .ok }
      .sorted { a, b in
        let ra = a.1.runsOutAt ?? .distantFuture, rb = b.1.runsOutAt ?? .distantFuture
        return ra != rb ? ra < rb : a.1.remaining < b.1.remaining
      }
      .first
    if let (p, w) = urgent {
      let percent = Format.percent(w.remaining)
      let tail = w.runsOutAt.map { "预计 \(Format.time($0)) 用完" }
        ?? w.resetsAt.map { "\(Format.countdownLong($0.timeIntervalSinceNow))后重置" } ?? ""
      let shortTail = w.runsOutAt.map { "\(Format.time($0)) 用完" }
        ?? w.resetsAt.map { "\(Format.countdownShort($0.timeIntervalSinceNow)) 后重置" } ?? ""
      return Headline(text: "\(p.name) \(w.label)只剩 \(percent)%\(tail.isEmpty ? "" : " · " + tail)",
                      short: "\(p.name) 只剩 \(percent)%\(shortTail.isEmpty ? "" : " · " + shortTail)", level: w.level)
    }
    guard let tight = tightest, let w = tight.binding else { return Headline(text: "都够用", level: .ok) }
    let percent = Format.percent(w.remaining)
    return Headline(text: "都够用 · 最紧的是 \(tight.name) \(w.label)，剩 \(percent)%",
                    short: "都够用 · 最紧 \(tight.name) \(percent)%", level: .ok)
  }
}

/// File reads of CodexBar's group container, off the main thread. macOS can hold such a read
/// behind its "access other apps' data" prompt for as long as the prompt is up, so callers stop
/// waiting after `timeout` (nil) instead of showing "loading" forever, and a read still stuck
/// from before is not joined by another.
enum BlockingRead {
  private static let lock = NSLock()
  private nonisolated(unsafe) static var stuck = false

  static func run<T>(timeout: TimeInterval = 15, _ work: @escaping @Sendable () -> T) async -> T? {
    let claimed = lock.withLock { () -> Bool in
      if stuck { return false }
      stuck = true
      return true
    }
    guard claimed else { return nil }
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      let once = Once()
      DispatchQueue.global(qos: .utility).async {
        let value = work()
        lock.withLock { stuck = false }
        if once.claim() { continuation.resume(returning: value) }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
        if once.claim() { continuation.resume(returning: nil) }
      }
    }
  }

  private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
      lock.withLock {
        if done { return false }
        done = true
        return true
      }
    }
  }
}
