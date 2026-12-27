// API list prices from LiteLLM's public table (model_prices_and_context_window.json), the table
// T3 Code prices local token use with. The alias rules below follow T3 Code's usagePricing.ts
// (pingdotgg/t3code, MIT); see NOTICE.
import Foundation

/// Dollars per token.
struct TokenRate: Equatable, Sendable {
  var input: Double
  var cacheRead: Double
  var cacheWrite: Double
  var output: Double
}

struct PriceTable: Sendable {
  private var rates: [String: TokenRate] = [:]
  /// 设置 › 账单计价: price Neon S as Neon while it has no public price of its own.
  var neonSAsNeon = true

  static let neonSKey = "neonSAsNeon"
  static let neonSNote = "Neon S 还没有公开价，暂按 Neon 估算"

  var count: Int { rates.count }

  /// LiteLLM's JSON. A model without both an input and an output price is left out, so it reads
  /// as 未计价 instead of understating the cost.
  init(litellm data: Data) throws {
    guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw CocoaError(.fileReadCorruptFile)
    }
    for (name, raw) in document {
      guard let entry = raw as? [String: Any], let rate = Self.rate(entry) else { continue }
      let key = name.trimmingCharacters(in: .whitespaces).lowercased()
      if !key.isEmpty { rates[key] = rate }
    }
    // "gemini/gemini-4-neon" also answers to "gemini-4-neon". A first-party listing wins over a
    // reseller's; two listings at different prices give no alias at all.
    var aliases: [String: (rate: TokenRate?, firstParty: Bool)] = [:]
    for (key, rate) in rates {
      let slash = key.firstIndex(of: "/")
      let alias = slash == nil
        ? (key.hasPrefix("anthropic.") ? String(key.dropFirst(10)) : key)
        : String(key[key.index(after: key.lastIndex(of: "/")!)...])
      guard !alias.isEmpty, alias != key, rates[alias] == nil else { continue }
      let firstParty = slash.map { Self.firstParty.contains(String(key[..<$0])) } ?? false
      if let held = aliases[alias] {
        if firstParty && !held.firstParty {
          aliases[alias] = (rate, true)
        } else if firstParty == held.firstParty, held.rate != nil, held.rate != rate {
          aliases[alias] = (nil, firstParty)
        }
      } else {
        aliases[alias] = (rate, firstParty)
      }
    }
    for (alias, held) in aliases { if let rate = held.rate { rates[alias] = rate } }
  }

  private static let firstParty: Set<String> = ["anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"]

  private static func rate(_ entry: [String: Any]) -> TokenRate? {
    func number(_ key: String) -> Double? { (entry[key] as? NSNumber)?.doubleValue }
    guard let input = number("input_cost_per_token"), let output = number("output_cost_per_token") else { return nil }
    return TokenRate(input: input, cacheRead: number("cache_read_input_token_cost") ?? input,
                     cacheWrite: number("cache_creation_input_token_cost") ?? input, output: output)
  }

  /// The price of a model as Antigravity names it: by its base name first, then as written.
  func rate(for model: String) -> TokenRate? {
    listed(model) ?? standIn(for: model).flatMap { rates[$0] }
  }

  /// The model whose price is borrowed for one that has none. Antigravity has run
  /// `gemini-4-neon-s` since 2026-12-23 under its own model id; Google lists no price for it, so
  /// this is a guess, unlike the suffixes in `baseModel`. A listed price takes over by itself.
  func standIn(for model: String) -> String? {
    guard neonSAsNeon, listed(model) == nil, Self.baseModel(Self.plain(model)) == "gemini-4-neon-s",
          rates["gemini-4-neon"] != nil else { return nil }
    return "gemini-4-neon"
  }

  private func listed(_ model: String) -> TokenRate? {
    let plain = Self.plain(model)
    return rates[Self.baseModel(plain)] ?? rates[plain]
  }

  private static func plain(_ model: String) -> String {
    let key = model.trimmingCharacters(in: .whitespaces).lowercased()
    return key.split(separator: "[").first.map(String.init) ?? key
  }

  /// Antigravity appends a variant to the model it ran: `gemini-4-neon-r`, `gemini-4-hydrogen-
  /// tiered-high`, `gemini-3.8-flash-n`. They bill as the base model. T3 Code strips only one of
  /// `-low/-medium/-high/-tiered/…`, so `-r` (today's Neon) and `-tiered-high` went unpriced there.
  static func baseModel(_ model: String) -> String {
    if model.range(of: #"^gemini-3-flash-(?:agent(?:-[ab])?|[ab])$"#, options: .regularExpression) != nil { return "gemini-3.5-flash" }
    if model == "gemini-3.7-flash-safety-le" { return "gemini-3.7-flash" }
    var base = model
    for _ in 0..<3 {
      base = base.replacingOccurrences(of: #"-(?:r|n|xhigh|extra-low|low|medium|high|tiered|control|thinking|agent)$"#,
                                       with: "", options: .regularExpression)
    }
    return base == "gemini-3-flash" ? "gemini-3-flash-preview" : base
  }
}

/// Keeps the price table as current as GitHub serves it. Each check is a conditional request
/// (If-None-Match): an unchanged table costs one empty 304. GitHub's CDN holds the file for five
/// minutes, so checking more often than that cannot see anything newer.
actor PriceBook {
  static let shared = PriceBook()
  static let source = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
  static let minimumInterval: TimeInterval = 5 * 60

  private(set) var table: PriceTable?
  /// When GitHub last confirmed the table (a 200 or a 304).
  private(set) var checkedAt: Date?
  private var etag: String?
  private var loadedCache = false
  private var checking: Task<Void, Never>?

  private static let dir: URL = {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("UsageBar")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }()
  private static let tableURL = dir.appendingPathComponent("litellm-prices.json")
  private static let metaURL = dir.appendingPathComponent("litellm-prices.meta.json")

  /// The table, checking GitHub first if the last check is older than `maxAge`.
  func current(maxAge: TimeInterval = PriceBook.minimumInterval) async -> PriceTable? {
    loadCache()
    if checkedAt.map({ Date().timeIntervalSince($0) >= maxAge }) ?? true { await check() }
    var table = table
    table?.neonSAsNeon = UserDefaults.standard.object(forKey: PriceTable.neonSKey) as? Bool ?? true
    return table
  }

  private func loadCache() {
    guard !loadedCache else { return }
    loadedCache = true
    if let data = try? Data(contentsOf: Self.tableURL) { table = try? PriceTable(litellm: data) }
    if table != nil, let data = try? Data(contentsOf: Self.metaURL),
       let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      etag = meta["etag"] as? String
      checkedAt = (meta["checkedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
    }
  }

  /// One request at a time; a failed check keeps the cached table and is retried next time.
  private func check() async {
    if let checking { await checking.value; return }
    let task = Task { await fetch() }
    checking = task
    await task.value
    checking = nil
  }

  private func fetch() async {
    var request = URLRequest(url: Self.source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    if let etag, table != nil { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
    guard let (data, response) = try? await URLSession.shared.data(for: request),
          let http = response as? HTTPURLResponse else { return }
    switch http.statusCode {
    case 304:
      checkedAt = Date()
    case 200:
      guard let parsed = try? PriceTable(litellm: data), parsed.count > 100 else { return }
      table = parsed
      etag = http.value(forHTTPHeaderField: "ETag")
      checkedAt = Date()
      try? data.write(to: Self.tableURL, options: .atomic)
    default:
      return
    }
    let meta: [String: Any] = ["etag": etag ?? "", "checkedAt": checkedAt?.timeIntervalSince1970 ?? 0]
    if let data = try? JSONSerialization.data(withJSONObject: meta) { try? data.write(to: Self.metaURL, options: .atomic) }
  }
}
