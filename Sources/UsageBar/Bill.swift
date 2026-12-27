import Foundation

/// Which bill the page shows.
enum BillScope: Hashable, Sendable {
  case today
  /// A past day, by its start. Over, so its bill is not recounted every minute.
  case day(Date)
  /// The last so many days, today included.
  case range(Int)

  /// A day's bill: `.today` when that day is today.
  static func on(_ date: Date, now: Date = Date()) -> BillScope {
    Calendar.current.isDate(date, inSameDayAs: now) ? .today : .day(Calendar.current.startOfDay(for: date))
  }

  static func yesterday(now: Date = Date()) -> BillScope { .day(BillBook.day(-1, from: now)) }

  /// `--bill` and `--print-bill` take one of: today, yesterday, 7, 30, 2026-12-16.
  init?(argument: String, now: Date = Date()) {
    if argument == "today" { self = .today; return }
    if argument == "yesterday" { self = .yesterday(now: now); return }
    if let days = Int(argument), (2...BillBook.length).contains(days) { self = .range(days); return }
    guard let date = BillBook.keyFormatter.date(from: argument) else { return nil }
    self = .on(date, now: now)
  }

  var includesToday: Bool { if case .day = self { false } else { true } }

  /// "今日账单", "昨日账单", "12月16日账单", "近 7 天账单".
  func title(now: Date = Date()) -> String {
    switch self {
    case .today: return "今日账单"
    case .range(let days): return "近 \(days) 天账单"
    case .day(let date):
      if self == .yesterday(now: now) { return "昨日账单" }
      let c = Calendar.current.dateComponents([.month, .day], from: date)
      return "\(c.month ?? 0)月\(c.day ?? 0)日账单"
    }
  }
}

/// Spend per model at API list prices, for one receipt: a day's, or several days added up.
struct Bill: Equatable, Sendable {
  struct Line: Identifiable, Equatable, Sendable {
    var id: String { model }
    let model: String
    var tokens: Double
    /// Nil: no public price for this model.
    var cost: Double?
    /// The cost is a guess at another model's price (Neon S at Neon's).
    var borrowedPrice = false
    /// A summary's last line of a service: the smaller models it stands for.
    var folded: [Line] = []

    /// "Opus 5.5", or "其余 3 个模型" for folded ones.
    var name: String { folded.isEmpty ? Bill.displayName(model) : "其余 \(folded.count) 个模型" }
  }

  struct Service: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    var lines: [Line]
    var subtotal: Double { lines.reduce(0) { $0 + ($1.cost ?? 0) } }
  }

  struct Day: Identifiable, Equatable, Sendable {
    var id: Date { date }
    let date: Date
    let used: Bool
    let total: Double
  }

  let scope: BillScope
  var services: [Service] = []
  /// Each day of a summary, oldest first. Empty on a single day's bill.
  var days: [Day] = []
  var generatedAt = Date()
  var pricesCheckedAt: Date?

  var total: Double { services.reduce(0) { $0 + $1.subtotal } }
  var tokens: Double { services.reduce(0) { $0 + $1.lines.reduce(0) { $0 + $1.tokens } } }
  var modelCount: Int { services.reduce(0) { $0 + $1.lines.reduce(0) { $0 + max(1, $1.folded.count) } } }
  var isEmpty: Bool { services.isEmpty }
  var hasBorrowedPrice: Bool { services.contains { $0.lines.contains { $0.borrowedPrice || $0.folded.contains(where: \.borrowedPrice) } } }
  var isSummary: Bool { !days.isEmpty }
  var usedDays: Int { days.count { $0.used } }
  /// Spend per day that had any use.
  var averageDay: Double { total / Double(max(1, usedDays)) }
  var peakDay: Day? { days.max { $0.total < $1.total } }

  /// A model id as people say it: claude-opus-5-5 → Opus 5.5, gemini-4-neon → Gemini 4 Neon,
  /// gpt-6.2-astra → GPT-6.2 Astra. Anything else is left as it is.
  static func displayName(_ model: String) -> String {
    let id = model.lowercased()
    func cap(_ s: Substring) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    if let m = id.wholeMatch(of: #/claude-(opus|sonnet|haiku|fable)-(\d+)(?:-(\d+))?/#) {
      return "\(cap(m.1)) \(m.2)\(m.3.map { ".\($0)" } ?? "")"
    }
    if let m = id.wholeMatch(of: #/gemini-(\d+(?:\.\d+)?)-([a-z]+)(?:-(.+))?/#) {
      return "Gemini \(m.1) \(cap(m.2))\(m.3.map { " " + $0.split(separator: "-").map(cap).joined(separator: " ") } ?? "")"
    }
    if let m = id.wholeMatch(of: #/gpt-([\d.]+)(?:-(.+))?/#) {
      return "GPT-\(m.1)\(m.2.map { " " + $0.split(separator: "-").map(cap).joined(separator: " ") } ?? "")"
    }
    return model
  }
}

/// The last 30 days, today included, from one scan: every bill the page can show is made from it.
/// - Claude, Codex: `codexbar cost`'s per-model breakdown of each day (CodexBar prices them).
/// - Antigravity: its conversation databases, priced with LiteLLM's table.
struct BillBook: Equatable, Sendable {
  /// What `codexbar cost` reports by default, and what the Antigravity ledger keeps.
  static let length = 30
  /// A summary lists this many models of a service and folds the rest into one line: a month's
  /// models would make the receipt taller than the screen.
  static let topModels = 3

  let days: [Bill.Day]
  private var services: [Date: [Bill.Service]] = [:]
  private var generatedAt: Date
  private var pricesCheckedAt: Date?

  init(report: Data?, antigravity: [AgyCall], prices: PriceTable?, pricesCheckedAt: Date?, now: Date = Date()) {
    generatedAt = now
    self.pricesCheckedAt = pricesCheckedAt
    let dates = (0..<Self.length).map { Self.day($0 - Self.length + 1, from: now) }
    let reported = Self.codexBarServices(report)
    let called = Self.antigravityLines(antigravity, days: dates, prices: prices)
    for date in dates {
      var list = reported[Self.keyFormatter.string(from: date)] ?? []
      if let lines = called[date] {
        list.append(Bill.Service(id: "antigravity", name: ProviderNames.name("antigravity"), lines: lines))
      }
      services[date] = Self.sorted(list)
    }
    days = dates.map { [services] date in
      let list = services[date] ?? []
      return Bill.Day(date: date, used: !list.isEmpty, total: list.reduce(0) { $0 + $1.subtotal })
    }
  }

  func bill(for scope: BillScope) -> Bill {
    var bill = Bill(scope: scope, generatedAt: generatedAt, pricesCheckedAt: pricesCheckedAt)
    switch scope {
    case .today: bill.services = days.last.flatMap { services[$0.date] } ?? []
    case .day(let date): bill.services = services[date] ?? []
    case .range(let count):
      bill.days = Array(days.suffix(count))
      bill.services = Self.sum(bill.days.flatMap { services[$0.date] ?? [] })
    }
    return bill
  }

  /// The start of the day `offset` days from now.
  static func day(_ offset: Int, from now: Date) -> Date {
    let calendar = Calendar.current
    return calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now)
  }

  // MARK: Adding up

  private static func sum(_ parts: [Bill.Service]) -> [Bill.Service] {
    var names: [String: String] = [:]
    var lines: [String: [String: Bill.Line]] = [:]
    for service in parts {
      names[service.id] = service.name
      for line in service.lines {
        var sum = lines[service.id]?[line.model] ?? Bill.Line(model: line.model, tokens: 0, cost: nil)
        sum.tokens += line.tokens
        if let cost = line.cost { sum.cost = (sum.cost ?? 0) + cost }
        if line.borrowedPrice { sum.borrowedPrice = true }
        lines[service.id, default: [:]][line.model] = sum
      }
    }
    return sorted(lines.map { id, byModel in Bill.Service(id: id, name: names[id] ?? id, lines: Array(byModel.values)) })
      .map { service in
        var service = service
        service.lines = fold(service.lines)
        return service
      }
  }

  /// Folding a single model would save no line, so it starts at two.
  private static func fold(_ lines: [Bill.Line]) -> [Bill.Line] {
    guard lines.count > topModels + 1 else { return lines }
    let rest = Array(lines.dropFirst(topModels))
    let costs = rest.compactMap(\.cost)
    return lines.prefix(topModels) + [Bill.Line(model: "*", tokens: rest.reduce(0) { $0 + $1.tokens },
                                                cost: costs.isEmpty ? nil : costs.reduce(0, +), folded: rest)]
  }

  /// Services and their lines, biggest spend first; services with no lines are left out.
  private static func sorted(_ services: [Bill.Service]) -> [Bill.Service] {
    services.filter { !$0.lines.isEmpty }
      .map { service in
        var service = service
        service.lines.sort(by: order)
        return service
      }
      .sorted { $0.subtotal != $1.subtotal ? $0.subtotal > $1.subtotal : $0.id < $1.id }
  }

  /// Biggest spend first; unpriced lines last, by tokens.
  private static func order(_ a: Bill.Line, _ b: Bill.Line) -> Bool {
    switch (a.cost, b.cost) {
    case let (x?, y?) where x != y: return x > y
    case (.some, nil): return true
    case (nil, .some): return false
    default: return a.tokens != b.tokens ? a.tokens > b.tokens : a.model < b.model
    }
  }

  // MARK: Sources

  private static func antigravityLines(_ calls: [AgyCall], days: [Date], prices: PriceTable?) -> [Date: [Bill.Line]] {
    let starts = days.map { $0.timeIntervalSince1970 * 1000 }
    var byDay: [Date: [String: Bill.Line]] = [:]
    for call in calls {
      guard let index = starts.lastIndex(where: { $0 <= call.timestamp }) else { continue }
      let model = PriceTable.baseModel(call.model)
      var line = byDay[days[index]]?[model] ?? Bill.Line(model: model, tokens: 0, cost: nil)
      line.tokens += Double(call.tokens)
      if let rate = prices?.rate(for: call.model) { line.cost = (line.cost ?? 0) + call.cost(rate) }
      if prices?.standIn(for: call.model) != nil { line.borrowedPrice = true }
      byDay[days[index], default: [:]][model] = line
    }
    return byDay.mapValues { Array($0.values) }
  }

  /// `codexbar cost --format json`: each provider's `daily` entries list that day's models.
  private static func codexBarServices(_ report: Data?) -> [String: [Bill.Service]] {
    guard let report, let entries = try? JSONSerialization.jsonObject(with: report) as? [[String: Any]] else { return [:] }
    var byDay: [String: [Bill.Service]] = [:]
    for entry in entries {
      guard entry["error"] == nil, let id = entry["provider"] as? String else { continue }
      for day in (entry["daily"] as? [[String: Any]]) ?? [] {
        guard let date = day["date"] as? String else { continue }
        let lines = ((day["modelBreakdowns"] as? [[String: Any]]) ?? []).compactMap { model -> Bill.Line? in
          guard let name = model["modelName"] as? String else { return nil }
          let tokens = CodexBarParsing.number(model["totalTokens"]) ?? 0
          let cost = CodexBarParsing.number(model["cost"])
          guard tokens > 0 || (cost ?? 0) > 0 else { return nil }
          return Bill.Line(model: name, tokens: tokens, cost: cost)
        }
        byDay[date, default: []].append(Bill.Service(id: id, name: ProviderNames.name(id), lines: lines))
      }
    }
    return byDay
  }

  /// "2026-12-16", the day keys of `codexbar cost`.
  static let keyFormatter: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()
}

extension AgyCall {
  /// What Antigravity's calls in a window add up to, for the cost card. Nil costs when no call
  /// in the window has a price.
  static func cost(_ calls: [AgyCall], prices: PriceTable?, now: Date = Date()) -> TokenCost? {
    let dayStart = Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000
    var cost = TokenCost()
    for call in calls {
      let tokens = Double(call.tokens)
      let price = prices?.rate(for: call.model).map(call.cost)
      cost.monthTokens += tokens
      if let price { cost.monthCost = (cost.monthCost ?? 0) + price }
      if call.timestamp >= dayStart {
        cost.todayTokens += tokens
        if let price { cost.todayCost = (cost.todayCost ?? 0) + price }
      }
    }
    return cost.isEmpty ? nil : cost
  }
}
