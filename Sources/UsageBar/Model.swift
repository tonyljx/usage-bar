import Foundation

/// How worried to be about a quota: drives the liquid color, the headline and the menu-bar icon.
enum Level: String, Equatable {
  case ok, warn, error
}

/// Spending compared with an even spread over the window.
struct Pace: Equatable {
  enum Tone: Equatable { case good, neutral, warn, error }
  let text: String
  let tone: Tone
}

/// One rate-limit window of a service (5 hours, 7 days, …).
struct QuotaWindow: Identifiable, Equatable {
  let id: String
  let label: String
  /// Percent used, 0…100.
  let used: Double
  let resetsAt: Date?
  let minutes: Int?
  /// Percent that would be used by now if usage were spread evenly over the window.
  let expected: Double?
  /// At the current rate, when the window runs dry; only set when that comes before the reset.
  let runsOutAt: Date?
  /// A window that has not started (no reset time and nothing used).
  let idle: Bool

  var remaining: Double { 100 - used }

  var level: Level {
    if idle { return .ok }
    if remaining <= 10 { return .error }
    if remaining <= 25 || runsOutAt != nil { return .warn }
    return .ok
  }

  var pace: Pace? {
    guard !idle, let expected else { return nil }
    if runsOutAt != nil { return Pace(text: "会提前用完", tone: level == .error ? .error : .warn) }
    let delta = used - expected
    if delta > 15 { return Pace(text: "过快", tone: .warn) }
    if delta > 5 { return Pace(text: "偏快", tone: .warn) }
    if delta < -15 { return Pace(text: "很充裕", tone: .good) }
    if delta < -3 { return Pace(text: "稳", tone: .good) }
    return Pace(text: "正好", tone: .neutral)
  }

  /// Builds a window, deriving the even-spread expectation and the run-out time when CodexBar
  /// does not supply them.
  static func make(id: String, label: String, used rawUsed: Double, resetsAt rawReset: Date?,
                   minutes: Int?, expected given: Double?, now: Date = Date()) -> QuotaWindow {
    let used = min(100, max(0, rawUsed))
    // CodexBar writes 1970-01-01 for a window that has not started.
    let resetsAt = rawReset.flatMap { $0.timeIntervalSince1970 > 1_000_000_000 ? $0 : nil }
    var expected = given
    if expected == nil, let minutes, let resetsAt {
      let span = Double(minutes) * 60
      expected = min(100, max(0, (span - resetsAt.timeIntervalSince(now)) / span * 100))
    }
    var runsOutAt: Date?
    if let minutes, let resetsAt, let e = expected, e > 0.5, used >= 3 {
      let elapsed = e / 100 * Double(minutes) * 60
      let secondsToFull = (100 - used) / (used / elapsed)
      let end = now.addingTimeInterval(secondsToFull)
      if end < resetsAt { runsOutAt = end }
    }
    return QuotaWindow(id: id, label: label, used: used, resetsAt: resetsAt, minutes: minutes,
                       expected: expected, runsOutAt: runsOutAt, idle: resetsAt == nil && used == 0)
  }
}

struct Fact: Identifiable, Equatable {
  var id: String { label }
  let label: String
  let value: String
  var unit: String = ""
  var help: String = ""
}

/// What a service's local usage would cost at API list prices. An estimate: subscriptions are
/// not billed this way. A nil cost means CodexBar has no price for it (tokens only).
struct TokenCost: Equatable {
  var todayTokens: Double = 0
  var todayCost: Double?
  var monthTokens: Double = 0
  var monthCost: Double?

  var isEmpty: Bool { todayTokens <= 0 && monthTokens <= 0 }
}

struct Provider: Identifiable, Equatable {
  let id: String
  let name: String
  /// The plan as CodexBar (or, for Claude, `~/.claude.json`) reports it.
  var plan: String?
  /// What the user typed in 设置 › 订阅套餐; wins over `plan`.
  var planOverride: String?
  var displayPlan: String? { planOverride ?? plan }
  var windows: [QuotaWindow] = []
  var facts: [Fact] = []
  /// Set when a service has no usable quota. A failed refresh with cached data keeps its windows.
  var error: String?
  var cacheWarning: String?
  var updatedAt: Date?
  /// Tokens counted from local session logs, priced at API rates when CodexBar knows the price.
  var tokenCost: TokenCost?

  /// The window the tube and the menu bar show: the tightest live one, except for Antigravity,
  /// which shows Gemini's weekly limit whatever its other windows say.
  var binding: QuotaWindow? {
    if id == "antigravity",
       let weekly = windows.first(where: { $0.minutes == 10080 && $0.label.hasPrefix("Gemini") }) {
      return weekly
    }
    let live = windows.filter { !$0.idle }
    return (live.isEmpty ? windows : live).min { $0.remaining < $1.remaining }
  }

  var level: Level { binding?.level ?? .ok }
  var measured: Bool { error == nil && binding != nil }
}

enum ProviderNames {
  static let names: [String: String] = [
    "claude": "Claude", "codex": "Codex", "grok": "Grok", "antigravity": "Antigravity", "cursor": "Cursor",
    "gemini": "Gemini", "copilot": "Copilot", "openrouter": "OpenRouter",
  ]

  static func name(_ id: String) -> String { names[id] ?? id.prefix(1).uppercased() + id.dropFirst() }

  /// The plan as it fits under a tube (about 85 pt): "SuperGrok Plus" → "SuperGrok+".
  static func shortPlan(_ plan: String) -> String {
    plan.hasSuffix(" Plus") ? String(plan.dropLast(5)) + "+" : plan
  }

  /// Claude Code's account tier in ~/.claude.json, e.g. default_claude_max_5x.
  static func claudePlan(account: [String: Any]) -> String? {
    let tier = ((account["userRateLimitTier"] as? String) ?? (account["organizationRateLimitTier"] as? String) ?? "").lowercased()
    if let range = tier.range(of: #"max_(\d+)x"#, options: .regularExpression) {
      return "Max " + tier[range].dropFirst(4)
    }
    if tier.contains("max") { return "Max" }
    if tier.contains("pro") { return "Pro" }
    return nil
  }

  static func plan(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty else { return nil }
    switch raw.lowercased() {
    case "prolite", "pro": return "Pro"
    case "plus": return "Plus"
    case "max": return "Max"
    case "team": return "Team"
    default: return raw
    }
  }

  /// A readable Chinese label for a window, from its length when known, else from its title.
  static func windowLabel(provider: String, key: String, minutes: Int?, title: String?) -> String {
    if let minutes {
      switch minutes {
      case 300: return title.map(prefix(of:)).map { $0 + "5 小时" } ?? "5 小时"
      case 1440: return "24 小时"
      case 10080:
        if provider == "claude" && key == "tertiary" { return "7 天 · Opus/Sonnet" }
        return title.map(prefix(of:)).map { $0 + "7 天" } ?? "7 天"
      case 43200, 44640: return "30 天"
      default: break
      }
    }
    if let title {
      let lower = title.lowercased()
      if lower.contains("5-hour") || lower == "session" { return prefix(of: title) + "5 小时" }
      if lower.contains("weekly") || title == "每周" { return prefix(of: title) + "7 天" }
      return title
    }
    switch key {
    case "primary": return "额度"
    case "secondary": return "周期额度"
    default: return "其他额度"
    }
  }

  /// "Gemini 5-hour" → "Gemini ", "Claude/GPT weekly" → "Claude / GPT ", "Weekly" → "".
  private static func prefix(of title: String) -> String {
    let words = title.split(separator: " ")
    guard words.count > 1 else { return "" }
    return words.dropLast().joined(separator: " ").replacingOccurrences(of: "/", with: " / ") + " "
  }
}
