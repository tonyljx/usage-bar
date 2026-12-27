import Foundation

/// Turns CodexBar's two payloads into `Provider`s:
/// - `codexbar usage --format json` / `codexbar serve` `/usage` (full detail, errors included);
/// - the app's widget snapshot (`widget-snapshot.json`, written after every refresh of CodexBar.app).
/// Both are read leniently as plain dictionaries: they are CodexBar's own formats, not a contract.
enum CodexBarParsing {
  typealias JSON = [String: Any]

  // MARK: CLI / serve

  static func providers(fromCLI data: Data, now: Date = Date()) throws -> [Provider] {
    let object = try JSONSerialization.jsonObject(with: data)
    let entries = (object as? [JSON]) ?? ((object as? JSON).map { [$0] } ?? [])
    return entries.compactMap { provider(fromCLI: $0, now: now) }
  }

  private static func provider(fromCLI entry: JSON, now: Date) -> Provider? {
    guard let id = entry["provider"] as? String else { return nil }
    var provider = Provider(id: id, name: ProviderNames.name(id))
    guard let usage = entry["usage"] as? JSON, entry["error"] == nil else {
      provider.error = ((entry["error"] as? JSON)?["message"] as? String) ?? "没有拿到数据"
      return provider
    }
    provider.updatedAt = date(usage["updatedAt"])
    let pace = entry["pace"] as? JSON ?? [:]
    // `extraRateWindows` is either the full set, repeating the slots with titles (Antigravity),
    // or windows on top of the slots (Claude's "Fable only"). Only in the first case do the
    // slots go: when every slot reappears among the extras.
    let slots = ["primary", "secondary", "tertiary"].compactMap { key in (usage[key] as? JSON).map { (key, $0) } }
    let extras = (usage["extraRateWindows"] as? [JSON] ?? []).enumerated().map { index, item in
      (key: item["id"] as? String ?? "extra\(index)", raw: item["window"] as? JSON ?? [:], title: item["title"] as? String)
    }
    let extrasAreFullSet = !extras.isEmpty && slots.allSatisfy { slot in extras.contains { sameWindow($0.raw, slot.1) } }
    if !extrasAreFullSet {
      for (key, raw) in slots {
        provider.windows.append(makeWindow(provider: provider, key: key, raw: raw, title: nil, pace: pace[key] as? JSON, now: now))
      }
    }
    for extra in extras {
      provider.windows.append(makeWindow(provider: provider, key: extra.key, raw: extra.raw, title: extra.title, pace: nil, now: now))
    }
    let dashboard = entry["openaiDashboard"] as? JSON
    let identity = usage["identity"] as? JSON
    provider.plan = ProviderNames.plan(dashboard?["accountPlan"] as? String
      ?? identity?["loginMethod"] as? String ?? usage["loginMethod"] as? String)

    let cost = usage["providerCost"] as? JSON
    if let credits = number((entry["credits"] as? JSON)?["remaining"])
      ?? (cost?["currencyCode"] as? String == "Credits" ? number(cost?["balance"]) : nil) {
      provider.facts.append(Fact(label: "额外积分", value: Format.grouped(credits)))
    } else if let cost, let limit = number(cost["limit"]), limit > 0 {
      let code = cost["currencyCode"] as? String
      provider.facts.append(Fact(label: cost["period"] as? String ?? "额外用量",
                                 value: Format.money(number(cost["used"]) ?? 0, code: code),
                                 unit: " / " + Format.money(limit, code: code)))
    }
    if let resets = usage["codexResetCredits"] as? JSON, let count = number(resets["availableCount"]), count > 0 {
      let soonest = (resets["credits"] as? [JSON] ?? [])
        .filter { $0["status"] as? String == "available" }
        .compactMap { date($0["expires_at"]) }.min()
      let label = soonest.map { "免费重置 · \(Format.monthDay($0)) 到期" } ?? "免费重置"
      provider.facts.append(Fact(label: label, value: Format.grouped(count), unit: " 次"))
    }
    return provider
  }

  // MARK: agy (Antigravity)

  /// `agy usage --json`: `command.data.groups[].buckets[]`, each with `window` (`5h` / `weekly`),
  /// `remaining_fraction` and `reset_time` (1970 for a window not started). Shown in CodexBar's
  /// order: per group, 5 hours before weekly.
  static func antigravity(fromAgy data: Data) throws -> Provider {
    guard let root = try JSONSerialization.jsonObject(with: data) as? JSON else { throw CocoaError(.fileReadCorruptFile) }
    var provider = Provider(id: "antigravity", name: ProviderNames.name("antigravity"))
    guard root["status"] as? String == "SUCCESS",
          let groups = ((root["command"] as? JSON)?["data"] as? JSON)?["groups"] as? [JSON], !groups.isEmpty else {
      provider.error = (root["error"] as? String) ?? (root["response"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "agy usage 没有返回额度"
      return provider
    }
    let now = Date()
    for group in groups {
      let name = (group["name"] as? String ?? "")
        .replacingOccurrences(of: " Models", with: "").replacingOccurrences(of: " models", with: "")
        .replacingOccurrences(of: "Claude and GPT", with: "Claude/GPT")
      let rank = { (bucket: JSON) in bucket["window"] as? String == "5h" ? 0 : 1 }
      let buckets = (group["buckets"] as? [JSON] ?? []).sorted { rank($0) < rank($1) }
      for bucket in buckets {
        let window = bucket["window"] as? String
        let minutes = window == "5h" ? 300 : window == "weekly" ? 10080 : nil
        let raw: JSON = [
          "windowMinutes": minutes as Any,
          "usedPercent": (1 - (number(bucket["remaining_fraction"]) ?? 1)) * 100,
          "resetsAt": bucket["reset_time"] as Any,
        ]
        let title = name + (window == "5h" ? " 5-hour" : window == "weekly" ? " weekly" : "")
        provider.windows.append(makeWindow(provider: provider, key: bucket["id"] as? String ?? title, raw: raw,
                                           title: title, pace: nil, now: now))
      }
    }
    provider.updatedAt = now
    return provider
  }

  private static func sameWindow(_ a: JSON, _ b: JSON) -> Bool {
    number(a["windowMinutes"]) == number(b["windowMinutes"])
      && number(a["usedPercent"]) == number(b["usedPercent"])
      && a["resetsAt"] as? String == b["resetsAt"] as? String
  }

  private static func makeWindow(provider: Provider, key: String, raw: JSON, title: String?, pace: JSON?, now: Date) -> QuotaWindow {
    let minutes = number(raw["windowMinutes"]).map { Int($0) }
    var reset = date(raw["resetsAt"])
    if reset == nil, provider.id == "claude", let measured = provider.updatedAt,
       let description = raw["resetDescription"] as? String, let minutes {
      reset = claudeReset(description, minutes: minutes, measured: measured, now: now)
    }
    return QuotaWindow.make(
      id: key,
      label: ProviderNames.windowLabel(provider: provider.id, key: key, minutes: minutes, title: title),
      used: number(raw["usedPercent"]) ?? 0,
      resetsAt: reset,
      minutes: minutes,
      expected: number(pace?["expectedUsedPercent"]),
      now: now
    )
  }

  /// CodexBar can return only a reset description for Claude, e.g.
  /// "Resets3:10am(Asia/Taipei)·3h59mof5h" or "ResetsDec19at5am(Asia/Taipei)·day1of7".
  private static func claudeReset(_ description: String, minutes: Int, measured: Date, now: Date) -> Date? {
    let text = description.prefix { $0 != "·" }.filter { !$0.isWhitespace }
    let pattern = #/
      (?i)resets
      (?:(?<month>[a-z]{3})(?<day>[0-9]{1,2})at)?
      (?<hour>[0-9]{1,2})(?::(?<minute>[0-9]{2}))?(?<period>am|pm)
      \((?<zone>[^()]+)\)
    /#
    guard let match = text.wholeMatch(of: pattern),
          let hour = Int(match.hour), (1...12).contains(hour),
          let minute = Int(match.minute ?? "0"), minute < 60,
          let zone = TimeZone(identifier: String(match.zone)) else { return nil }

    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US_POSIX")
    calendar.timeZone = zone
    let hour24 = hour % 12 + (match.period.lowercased() == "pm" ? 12 : 0)
    var parts = DateComponents(hour: hour24, minute: minute, second: 0)
    if let month = match.month, let day = match.day {
      guard let index = calendar.shortMonthSymbols.firstIndex(where: { $0.lowercased() == month.lowercased() }),
            let value = Int(day), (1...31).contains(value) else { return nil }
      parts.month = index + 1
      parts.day = value
    }
    // Resolve missing date/year relative to the measurement. Reopening yesterday's cache
    // must never turn an expired reset into today's next reset.
    guard let reset = calendar.nextDate(after: measured, matching: parts, matchingPolicy: .strict),
          reset > now, reset.timeIntervalSince(measured) <= Double(minutes) * 60 else { return nil }
    return reset
  }

  // MARK: Widget snapshot

  struct Snapshot {
    let generatedAt: Date?
    let providers: [Provider]
  }

  static func snapshot(from data: Data, now: Date = Date()) throws -> Snapshot {
    guard let root = try JSONSerialization.jsonObject(with: data) as? JSON else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let entries = root["entries"] as? [JSON] ?? []
    let enabled = root["enabledProviders"] as? [String] ?? entries.compactMap { $0["provider"] as? String }
    let byID = Dictionary(entries.compactMap { e in (e["provider"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
    let providers: [Provider] = enabled.map { id in
      guard let entry = byID[id] else {
        var missing = Provider(id: id, name: ProviderNames.name(id))
        missing.error = "CodexBar 还没拿到它的数据，可能需要登录或在 CodexBar 里重试"
        return missing
      }
      return provider(fromSnapshot: entry, id: id, now: now)
    }
    return Snapshot(generatedAt: date(root["generatedAt"]), providers: providers)
  }

  private static func provider(fromSnapshot entry: JSON, id: String, now: Date) -> Provider {
    var provider = Provider(id: id, name: ProviderNames.name(id))
    provider.updatedAt = date(entry["updatedAt"])
    let slots = ["primary", "secondary", "tertiary"].compactMap { key in (entry[key] as? JSON).map { (key, $0) } }
    var usedSlots = Set<String>()
    let rows = entry["usageRows"] as? [JSON] ?? []

    for (index, row) in rows.enumerated() {
      let rowID = row["id"] as? String ?? "row\(index)"
      let title = row["title"] as? String
      // A row carries its window, names a slot, or (Antigravity) only a percentage that
      // matches one of the slots; anything else is shown without a reset time.
      var raw = row["window"] as? JSON
      var key = rowID
      if raw == nil, let slot = slots.first(where: { $0.0 == rowID }) { raw = slot.1 }
      if raw == nil, let left = number(row["percentLeft"]),
         let slot = slots.first(where: { !usedSlots.contains($0.0) && abs(100 - (number($0.1["usedPercent"]) ?? -1) - left) < 0.5 }) {
        raw = slot.1
        key = slot.0
      }
      if let slotKey = slots.first(where: { $0.1 as NSDictionary == raw.map { $0 as NSDictionary } })?.0 { usedSlots.insert(slotKey) }
      let window = raw ?? ["usedPercent": 100 - (number(row["percentLeft"]) ?? 100)]
      provider.windows.append(makeWindow(provider: provider, key: key, raw: window, title: title, pace: nil, now: now))
    }
    if rows.isEmpty {
      for (key, raw) in slots {
        provider.windows.append(makeWindow(provider: provider, key: key, raw: raw, title: nil, pace: nil, now: now))
      }
    }

    if let credits = number(entry["creditsRemaining"]) {
      provider.facts.append(Fact(label: "额外积分", value: Format.grouped(credits)))
    }
    if let tokens = entry["tokenUsage"] as? JSON { attach(tokenCost(tokens), to: &provider) }
    return provider
  }

  // MARK: Token cost

  /// The snapshot's `tokenUsage` and each entry of `codexbar cost --format json` share these keys.
  /// CodexBar counts tokens from the local session logs and prices them at API list prices.
  static func tokenCost(_ json: JSON) -> TokenCost? {
    let cost = TokenCost(todayTokens: number(json["sessionTokens"]) ?? 0, todayCost: number(json["sessionCostUSD"]),
                         monthTokens: number(json["last30DaysTokens"]) ?? 0, monthCost: number(json["last30DaysCostUSD"]))
    return cost.isEmpty ? nil : cost
  }

  /// `codexbar cost --format json`, by service id.
  static func tokenCosts(fromCLI data: Data) -> [String: TokenCost] {
    let entries = (try? JSONSerialization.jsonObject(with: data) as? [JSON]) ?? []
    var result: [String: TokenCost] = [:]
    for entry in entries where entry["error"] == nil {
      if let id = entry["provider"] as? String, let cost = tokenCost(entry) { result[id] = cost }
    }
    return result
  }

  /// Stores the cost. It is shown in the cost card (summed over services), not per service.
  static func attach(_ cost: TokenCost?, to provider: inout Provider) {
    guard let cost else { return }
    provider.tokenCost = cost
  }

  // MARK: Helpers

  static func number(_ value: Any?) -> Double? {
    switch value {
    case let n as NSNumber: return n.doubleValue
    case let s as String: return Double(s)
    default: return nil
    }
  }

  private static let isoFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  private static let iso = ISO8601DateFormatter()

  static func date(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    return iso.date(from: text) ?? isoFractional.date(from: text)
  }
}
