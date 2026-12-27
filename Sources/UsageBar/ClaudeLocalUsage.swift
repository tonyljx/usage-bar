import Foundation

/// Claude Code's local status line, its account-scoped usage cache, and its live get_usage reply.
enum ClaudeLocalUsage {
  typealias JSON = [String: Any]

  struct Reading: Equatable {
    let at: Date
    let windows: [QuotaWindow]

    /// Recompute pace and elapsed resets without changing the time the data was measured.
    func evaluated(at now: Date) -> Reading {
      Reading(at: at, windows: windows.map {
        let ended = $0.resetsAt.map { $0 <= now } ?? false
        return QuotaWindow.make(id: $0.id, label: $0.label, used: ended ? 0 : $0.used,
                                resetsAt: ended ? nil : $0.resetsAt, minutes: $0.minutes, expected: nil, now: now)
      })
    }
  }

  struct Account: Equatable {
    let id: String
    let organization: String?
    let email: String?
  }

  struct Local {
    var account: Account?
    var plan: String?
    var reading: Reading?
  }

  static let statusLineURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("UsageBar/claude-rate-limits.json")
  static let claudeJSONURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")

  static func read(now: Date = Date()) -> Local? {
    guard let data = try? Data(contentsOf: claudeJSONURL) else { return nil }
    return local(data, line: try? Data(contentsOf: statusLineURL), now: now)
  }

  /// nil means an unreadable file. A valid file with no login means the user signed out.
  static func local(_ data: Data, line: Data?, now: Date) -> Local? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? JSON else { return nil }
    guard let profile = root["oauthAccount"] as? JSON,
          let id = profile["accountUuid"] as? String, !id.isEmpty else { return Local() }
    let account = Account(id: id, organization: profile["organizationUuid"] as? String,
                          email: profile["emailAddress"] as? String)
    let cached = cachedUsage(root, now: now)
    // The original statusline.sh writes no account ID. Only trust a newer sample if its weekly
    // reset matches this login's cache. Never reuse an orphaned line when the account changes.
    var status: Reading?
    if let cached, let line, let sample = statusLine(line, now: now), sample.at > cached.at,
       let week = cached.windows.first(where: { $0.id == "secondary" })?.resetsAt,
       let reset = sample.windows.first(where: { $0.id == "secondary" })?.resetsAt,
       abs(week.timeIntervalSince(reset)) < 1 {
      status = sample
    }
    return Local(account: account, plan: ProviderNames.claudePlan(account: profile),
                 reading: merge(statusLine: status, cached: cached))
  }

  static func merge(statusLine line: Reading?, cached: Reading?) -> Reading? {
    guard let line else { return cached }
    guard let cached, cached.at > line.at else {
      let extra = cached?.windows.filter { window in !line.windows.contains { $0.id == window.id } } ?? []
      return Reading(at: line.at, windows: line.windows + extra)
    }
    return cached
  }

  static func statusLine(_ data: Data, now: Date) -> Reading? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? JSON,
          let at = CodexBarParsing.number(root["at"]).map(Date.init(timeIntervalSince1970:)),
          let limits = root["rate_limits"] as? JSON else { return nil }
    return parse(limits, at: at, now: now, statusLine: true)
  }

  static func claudeJSON(_ data: Data, now: Date) -> Reading? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? JSON else { return nil }
    return cachedUsage(root, now: now)
  }

  private static func cachedUsage(_ root: JSON, now: Date) -> Reading? {
    guard let cache = root["cachedUsageUtilization"] as? JSON,
          let ms = CodexBarParsing.number(cache["fetchedAtMs"]),
          let usage = cache["utilization"] as? JSON,
          let owner = cache["accountUuid"] as? String, !owner.isEmpty,
          owner == (root["oauthAccount"] as? JSON)?["accountUuid"] as? String else { return nil }
    return parse(usage, at: Date(timeIntervalSince1970: ms / 1000), now: now)
  }

  static func response(_ response: JSON, now: Date) -> Reading? {
    guard response["rate_limits_available"] as? Bool == true,
          let usage = response["rate_limits"] as? JSON else { return nil }
    return parse(usage, at: now, now: now)
  }

  /// get_usage and ~/.claude.json share the same limit fields. The status line uses epoch seconds.
  private static func parse(_ usage: JSON, at: Date, now: Date, statusLine: Bool = false) -> Reading? {
    guard at.timeIntervalSince1970 > 0, at.timeIntervalSince(now) <= 60 else { return nil }
    var windows: [QuotaWindow] = []
    func append(_ raw: JSON, id: String, model: String? = nil, minutes: Int, percent: String) {
      guard !windows.contains(where: { $0.id == id }),
            let used = CodexBarParsing.number(raw[percent + "_precise"]) ?? CodexBarParsing.number(raw[percent]),
            used.isFinite, used >= 0 else { return }
      let reset = statusLine ? CodexBarParsing.number(raw["resets_at"]).map(Date.init(timeIntervalSince1970:))
                             : CodexBarParsing.date(raw["resets_at"])
      let label = ProviderNames.windowLabel(provider: "claude", key: id, minutes: minutes, title: model.map { "\($0) only" })
      let ended = reset.map { $0 <= now } ?? false
      windows.append(QuotaWindow.make(id: id, label: label, used: ended ? 0 : used, resetsAt: ended ? nil : reset,
                                      minutes: minutes, expected: nil, now: now))
    }
    for (id, key, minutes) in [("primary", "five_hour", 300), ("secondary", "seven_day", 10080)] {
      if let limit = usage[key] as? JSON {
        append(limit, id: id, minutes: minutes, percent: statusLine ? "used_percentage" : "utilization")
      }
    }
    guard !windows.isEmpty else { return nil }
    for limit in usage["limits"] as? [JSON] ?? [] where limit["kind"] as? String == "weekly_scoped" {
      guard let model = ((limit["scope"] as? JSON)?["model"] as? JSON)?["display_name"] as? String else { continue }
      append(limit, id: limit["scope_key"] as? String ?? model.lowercased(), model: model, minutes: 10080, percent: "percent")
    }
    for limit in usage["model_scoped"] as? [JSON] ?? [] {
      guard let model = limit["display_name"] as? String,
            !windows.contains(where: { $0.label == "\(model) 7 天" }) else { continue }
      append(limit, id: model.lowercased(), model: model, minutes: 10080, percent: "utilization")
    }
    return Reading(at: at, windows: windows)
  }
}
