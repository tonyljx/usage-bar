import Foundation

/// State for one Claude Code login. Kept separate from the CodexBar list so a widget update,
/// a cost rescan or an empty list cannot drop a live reading or change its timestamp.
struct ClaudeQuota {
  static let interval: TimeInterval = 300
  private(set) var account: ClaudeLocalUsage.Account?
  private(set) var reading: ClaudeLocalUsage.Reading?
  private var plan: String?
  private var lastAttempt: Date?
  private var failure: ClaudeCLI.Failure?

  mutating func update(_ local: ClaudeLocalUsage.Local?, now: Date) {
    if let local {
      if local.account != account {
        self = ClaudeQuota()
        account = local.account
      }
      plan = local.plan
      if failure != .accountChanged, let sample = local.reading, sample.at > (reading?.at ?? .distantPast) {
        reading = sample
        if sample.at > (lastAttempt ?? .distantPast) { failure = nil }
      }
    }
    reading = reading?.evaluated(at: now)
  }

  func due(at now: Date) -> Bool {
    now.timeIntervalSince(max(reading?.at ?? .distantPast, lastAttempt ?? .distantPast)) >= Self.interval
  }

  /// Manual refresh bypasses the age check. A failed attempt also delays automatic retries.
  mutating func begin(force: Bool, now: Date) -> Bool {
    guard force || due(at: now) else { return false }
    lastAttempt = now
    return true
  }

  mutating func finish(_ result: Result<ClaudeLocalUsage.Reading, Error>, for login: ClaudeLocalUsage.Account?,
                       now: Date) {
    guard login == account else { return }
    switch result {
    case .success(let sample):
      if sample.at >= (reading?.at ?? .distantPast) { reading = sample }
      failure = nil
    case .failure(let error):
      failure = error as? ClaudeCLI.Failure ?? .unavailable
      if failure == .accountChanged { reading = nil }
    }
    reading = reading?.evaluated(at: now)
  }

  func provider(now: Date, hasCLI: Bool) -> Provider? {
    guard hasCLI || account != nil else { return nil }
    var value = Provider(id: "claude", name: ProviderNames.name("claude"), plan: plan)
    guard let reading else {
      if let failure { value.error = failure.localizedDescription }
      else if account == nil { value.error = "请先登录 Claude Code" }
      else if !hasCLI { value.error = "找不到 Claude Code 命令" }
      else { value.error = "还没有 Claude Code 的额度数据" }
      return value
    }
    value.windows = reading.windows
    value.updatedAt = reading.at
    value.cacheWarning = failure?.localizedDescription
    if value.cacheWarning == nil, now.timeIntervalSince(reading.at) >= Self.interval {
      value.cacheWarning = "正在使用 Claude Code 上次记录的额度"
    }
    return value
  }

  /// Replace even a newer CodexBar reading, which may belong to another browser account.
  /// Preserve token costs (local log data) and keep one stable slot next to Codex.
  func applying(to list: [Provider], now: Date, hasCLI: Bool) -> [Provider] {
    guard var current = provider(now: now, hasCLI: hasCLI) else { return list }
    current.tokenCost = list.first { $0.id == "claude" }?.tokenCost
    var others = list.filter { $0.id != "claude" }
    let index = list.firstIndex { $0.id == "claude" } ?? others.firstIndex { $0.id == "codex" }.map { $0 + 1 } ?? 0
    others.insert(current, at: index)
    return others
  }
}
