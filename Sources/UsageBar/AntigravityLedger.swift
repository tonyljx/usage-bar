// Antigravity's token use, read from its local conversation databases
// (~/.gemini/antigravity*/conversations/*.db): one SQLite file per conversation, one protobuf
// record per model call. A port of T3 Code's antigravityUsageReader.ts (pingdotgg/t3code, MIT;
// see NOTICE). Local reads only: nothing is sent anywhere, so it is not a second fetcher.
import Foundation
import SQLite3

/// One model call, after merging the copies the same call leaves in `gen_metadata` and `steps`.
struct AgyCall: Codable, Sendable {
  var timestamp: Double  // ms since 1970
  var model: String
  var modelId: Int
  var keys: [String]
  var uncached: Int
  var cached: Int
  var cacheWrite: Int
  var output: Int  // thinking included
  /// How sure the model name is (4 named by the call itself … 0 unknown) and the time (2 … 0).
  var modelQuality: Int
  var timeQuality: Int

  var tokens: Int { uncached + cached + cacheWrite + output }

  func cost(_ rate: TokenRate) -> Double {
    Double(uncached) * rate.input + Double(cached) * rate.cacheRead + Double(cacheWrite) * rate.cacheWrite + Double(output) * rate.output
  }
}

actor AntigravityLedger {
  static let shared = AntigravityLedger()
  /// Kept per file: a day more than the cost card's 30 days, for the day boundary.
  static let keepDays: Double = 31

  private struct FileEntry: Codable {
    var fingerprint: String
    var calls: [AgyCall]
    /// Model id → name this file saw; "" when it saw two names for one id.
    var models: [Int: String]
  }

  private var files: [String: FileEntry] = [:]
  private var loaded = false
  private var dirty = false

  private static let cacheURL: URL = {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("UsageBar")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("antigravity-ledger.json")
  }()

  /// Where Antigravity (IDE, CLI, older builds) keeps conversations, as T3 Code looks for them.
  static func roots() -> [URL] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let gemini = ["antigravity", "antigravity-cli", "antigravity-ide", "antigravity-backup"]
      .map { home.appendingPathComponent(".gemini/\($0)") }
    return (gemini + [home.appendingPathComponent(".config/antigravity")]).map { root in
      let nested = root.appendingPathComponent("conversations")
      return FileManager.default.fileExists(atPath: nested.path) ? nested : root
    }
  }

  /// Every call since `since`. Only files changed since the last scan are read again.
  func calls(since: Date) -> [AgyCall] {
    loadCache()
    let keepFrom = Date().addingTimeInterval(-Self.keepDays * 86_400)
    var seen = Set<String>()
    for root in Self.roots() {
      for path in Self.databases(under: root) {
        let canonical = (path as NSString).resolvingSymlinksInPath
        guard seen.insert(canonical).inserted else { continue }
        let fingerprint = Self.fingerprint(canonical)
        // Nothing in a file last written before the window can fall inside it.
        if fingerprint.modified < keepFrom { files[canonical] = nil; continue }
        if files[canonical]?.fingerprint == fingerprint.text { continue }
        guard let read = AgyDatabase.read(path: canonical, fallback: fingerprint.modified) else { continue }
        files[canonical] = FileEntry(fingerprint: fingerprint.text,
                                     calls: read.calls.filter { $0.timestamp >= keepFrom.timeIntervalSince1970 * 1000 },
                                     models: read.models)
        dirty = true
      }
    }
    for key in files.keys where !seen.contains(key) { files[key] = nil; dirty = true }
    saveCache()
    return merged().filter { $0.timestamp >= since.timeIntervalSince1970 * 1000 }
  }

  /// Joins the copies of one call (same request id) across tables and files, keeping the largest
  /// count of each kind and the best-known model and time; fills unnamed models from what other
  /// calls with the same model id were called.
  private func merged() -> [AgyCall] {
    var learned: [Int: String] = [:]
    for entry in files.values {
      for (id, name) in entry.models {
        if let previous = learned[id], previous != name { learned[id] = "" } else { learned[id] = name }
      }
    }
    var groups: [AgyCall] = []
    var parent: [Int] = []
    var byKey: [String: Int] = [:]
    func find(_ i: Int) -> Int {
      var i = i
      while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
      return i
    }
    for path in files.keys.sorted() {
      for var call in files[path]!.calls {
        if call.modelQuality < 4 {
          let known = learned[call.modelId].flatMap { $0.isEmpty ? nil : $0 }
          let fallback = learned[call.modelId] == "" ? nil : AgyDatabase.modelIds[call.modelId]
          call.model = known ?? fallback ?? (call.model.isEmpty ? (call.modelId > 0 ? "antigravity-model-\(call.modelId)" : "antigravity-unknown") : call.model)
          call.modelQuality = known != nil ? 3 : fallback != nil ? 2 : call.modelQuality
        }
        let index = groups.count
        groups.append(call)
        parent.append(index)
        for key in call.keys {
          if let other = byKey[key] {
            let a = find(index), b = find(other)
            if a != b {
              var target = groups[b]
              let source = groups[a]
              target.uncached = max(target.uncached, source.uncached)
              target.cached = max(target.cached, source.cached)
              target.cacheWrite = max(target.cacheWrite, source.cacheWrite)
              target.output = max(target.output, source.output)
              if source.modelQuality > target.modelQuality { target.model = source.model; target.modelQuality = source.modelQuality }
              if source.timeQuality > target.timeQuality || (source.timeQuality == target.timeQuality && source.timestamp < target.timestamp) {
                target.timestamp = source.timestamp
                target.timeQuality = source.timeQuality
              }
              groups[b] = target
              parent[a] = b
            }
          }
          byKey[key] = index
        }
      }
    }
    return groups.indices.filter { find($0) == $0 }.map { groups[$0] }
  }

  private static func databases(under root: URL) -> [String] {
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    return walker.compactMap { ($0 as? URL)?.path }.filter { $0.hasSuffix(".db") }.sorted()
  }

  /// Size and change times of the database and its WAL: new rows land in the WAL first.
  private static func fingerprint(_ path: String) -> (text: String, modified: Date) {
    func part(_ path: String) -> (String, Date)? {
      var info = stat()
      guard stat(path, &info) == 0 else { return nil }
      let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
      let ctime = Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9
      return ("\(info.st_size):\(mtime):\(ctime)", Date(timeIntervalSince1970: mtime))
    }
    let db = part(path), wal = part(path + "-wal")
    let modified = max(db?.1 ?? .distantPast, wal?.1 ?? .distantPast)
    return ("\(db?.0 ?? "-")/\(wal?.0 ?? "-")", modified)
  }

  private func loadCache() {
    guard !loaded else { return }
    loaded = true
    if let data = try? Data(contentsOf: Self.cacheURL), let cached = try? JSONDecoder().decode([String: FileEntry].self, from: data) {
      files = cached
    }
  }

  private func saveCache() {
    guard dirty else { return }
    dirty = false
    if let data = try? JSONEncoder().encode(files) { try? data.write(to: Self.cacheURL, options: .atomic) }
  }
}

// MARK: - One database

private enum AgyDatabase {
  /// Antigravity's numeric model ids, for calls that do not name their model (from T3 Code).
  static let modelIds: [Int: String] = [
    246: "gemini-2.5-pro", 312: "gemini-2.5-flash", 313: "gemini-2.5-flash-thinking", 329: "gemini-2.5-flash-thinking",
    330: "gemini-2.5-flash-lite", 281: "claude-sonnet-4", 282: "claude-sonnet-4", 290: "claude-opus-4", 291: "claude-opus-4",
    333: "claude-sonnet-4-5", 334: "claude-sonnet-4-5", 340: "claude-haiku-4-5", 341: "claude-haiku-4-5",
    342: "gpt-oss-120b-medium", 1026: "claude-opus-4-6", 1035: "claude-sonnet-4-6", 1016: "gemini-3.1-pro",
    1036: "gemini-3.1-pro", 1037: "gemini-3.1-pro", 1018: "gemini-3-flash-preview", 1084: "gemini-3-flash-preview",
    1047: "gemini-3-flash-preview", 1020: "gemini-3.5-flash-medium", 1021: "gemini-3.1-flash-image",
    1050: "gemini-3.1-flash-lite", 1071: "gemini-3.6-flash-high", 1072: "gemini-3.6-flash-medium",
    1073: "gemini-3.6-flash-low", 1132: "gemini-3.5-flash-high", 1133: "gemini-3.5-flash-high",
    1187: "gemini-3.5-flash-extra-low", 1196: "gemini-3.6-flash", 1266: "gemini-3.6-flash",
    1298: "gemini-3.7-flash-high", 1299: "gemini-3.7-flash-medium", 1300: "gemini-3.7-flash-low",
    1301: "gemini-3.7-flash-tiered", 1318: "gemini-3.8-flash-high", 1319: "gemini-3.8-flash-medium",
    1320: "gemini-3.8-flash-low", 1322: "gemini-3.8-flash-tiered", 1402: "claude-opus-5-5",
    1417: "gemini-4-argon", 1418: "gemini-4-argon", 1419: "gemini-4-argon",
  ]

  struct Metadata {
    var model: String
    var modelId: Int
    var timestamp: Double?
    var usages: [Proto]
  }

  static func read(path: String, fallback: Date) -> (calls: [AgyCall], models: [Int: String])? {
    // The databases are in WAL mode. A plain read-only open needs the -shm file, which a closed
    // conversation does not have; then `immutable` reads the file as it is (there is no WAL to
    // miss). Neither way creates or changes anything in Antigravity's folder.
    var tables = Set<String>()
    var db: OpaquePointer?
    for uri in ["file:\(percentEncoded(path))?mode=ro", "file:\(percentEncoded(path))?immutable=1"] {
      var handle: OpaquePointer?
      if sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let handle {
        sqlite3_busy_timeout(handle, 100)
        let names = rows(handle, "SELECT name FROM sqlite_master WHERE type = 'table'") { stmt in text(stmt, 0) }
        if !names.isEmpty { db = handle; tables = Set(names); break }
      }
      sqlite3_close(handle)
    }
    guard let db else { return nil }
    defer { sqlite3_close(db) }
    guard tables.contains("gen_metadata") || tables.contains("steps") else { return nil }

    let generations: [(Int, Metadata)] = tables.contains("gen_metadata")
      ? rows(db, "SELECT idx, data FROM gen_metadata ORDER BY idx") { stmt in
          blob(stmt, 1).flatMap { metadata($0, step: false) }.map { (Int(sqlite3_column_int64(stmt, 0)), $0) }
        }.compactMap { $0 }
      : []
    var trajectory: Double?
    if tables.contains("trajectory_metadata_blob") {
      for data in rows(db, "SELECT data FROM trajectory_metadata_blob", { blob($0, 0) }) {
        if trajectory == nil, let data, let root = Proto(data) { trajectory = root.message(2).flatMap(timestamp) }
      }
    }
    let steps: [(Int, Metadata)] = tables.contains("steps")
      ? rows(db, "SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx") { stmt in
          blob(stmt, 1).flatMap { metadata($0, step: true) }.map { (Int(sqlite3_column_int64(stmt, 0)), $0) }
        }.compactMap { $0 }
      : []

    var models: [Int: String] = [:]
    for (_, entry) in generations + steps where entry.modelId > 0 && isConcrete(entry.model) {
      if let previous = models[entry.modelId], previous != entry.model { models[entry.modelId] = "" } else { models[entry.modelId] = entry.model }
    }

    let session = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    let byIndex = Dictionary(generations, uniquingKeysWith: { a, _ in a })
    var calls: [AgyCall] = []
    for (source, entries) in [("step", steps), ("generation", generations)] {
      for (index, (idx, entry)) in entries.enumerated() {
        for (usageIndex, usage) in entry.usages.enumerated() {
          let modelId = usage.int(1).flatMap { $0 == 0 ? nil : $0 } ?? entry.modelId
          let generation = source == "step" ? byIndex[idx] : nil
          let matches = { (m: Metadata) in modelId == 0 || m.modelId == modelId }
          let model = matches(entry) && !entry.model.isEmpty ? entry.model : generation.flatMap { matches($0) ? $0.model : nil } ?? ""
          let output = max(usage.int(3) ?? 0, (usage.int(9) ?? 0) + (usage.int(10) ?? 0))
          let uncached = usage.int(2) ?? 0, cached = usage.int(5) ?? 0, write = usage.int(4) ?? 0
          guard uncached + cached + write + output > 0 else { continue }
          let keys = [11, 12, 7].compactMap { key in usage.text(key).flatMap { $0.isEmpty ? nil : "antigravity:\(key):\($0)" } }
          calls.append(AgyCall(
            timestamp: entry.timestamp ?? trajectory ?? fallback.timeIntervalSince1970 * 1000,
            model: model, modelId: modelId,
            keys: keys.isEmpty ? ["antigravity:\(session):\(source):\(index):\(usageIndex)"] : keys,
            uncached: uncached, cached: cached, cacheWrite: write, output: output,
            modelQuality: isConcrete(model) ? 4 : model.isEmpty ? 0 : 1,
            timeQuality: entry.timestamp != nil ? 2 : trajectory != nil ? 1 : 0))
        }
      }
    }
    return (calls, models)
  }

  /// A `gen_metadata` row keeps its call under field 1; a `steps` row is the call itself. The
  /// field numbers for usage, retries, names and times differ between the two.
  static func metadata(_ bytes: [UInt8], step: Bool) -> Metadata? {
    guard let root = Proto(bytes[...]) else { return nil }
    guard let data = step ? root : root.message(1) else { return nil }
    let model = step ? (data.message(24) ?? Proto.empty) : data
    let primary = data.message(step ? 9 : 4)
    var usages = primary.map { [$0] } ?? []
    for retry in data.bytesAll(step ? 28 : 17) {
      if let usage = Proto(retry)?.message(2) { usages.append(usage) }
    }
    let names = [model.text(step ? 12 : 19), model.text(step ? 8 : 21)].map { modelName($0 ?? "") }
    let name = names.first(where: isConcrete)
      ?? names.first { !$0.isEmpty && $0.range(of: #"^model[_-]"#, options: .regularExpression) == nil } ?? ""
    let time = step ? (data.message(8).flatMap(timestamp) ?? data.message(1).flatMap(timestamp))
                    : data.message(9)?.message(4).flatMap(timestamp)
    let modelId = model.int(step ? 1 : 3).flatMap { $0 == 0 ? nil : $0 } ?? primary?.int(1) ?? 0
    return Metadata(model: name, modelId: modelId, timestamp: time, usages: usages)
  }

  static func timestamp(_ message: Proto) -> Double? {
    guard let seconds = message.int(1), seconds > 0 else { return nil }
    return Double(seconds) * 1000 + Double((message.int(2) ?? 0) / 1_000_000)
  }

  /// "Gemini 4 Neon (XHigh)" → "gemini-4-neon-xhigh"; "Claude 4.5 Sonnet" → "claude-sonnet-4-5".
  static func modelName(_ name: String) -> String {
    guard !name.isEmpty else { return "" }
    var n = name.lowercased()
      .replacingOccurrences(of: #"\s*\(([^)]*)\)\s*$"#, with: "-$1", options: .regularExpression)
      .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
    if n.hasPrefix("claude-") {
      n = n.replacingOccurrences(of: #"^claude-(\d+(?:\.\d+)?)-(sonnet|opus|haiku)"#, with: "claude-$2-$1", options: .regularExpression)
        .replacingOccurrences(of: ".", with: "-")
    }
    return n
  }

  static func isConcrete(_ model: String) -> Bool {
    model.range(of: #"^(?:gemini-\d|claude-(?:sonnet|opus|haiku)-\d|gpt-)"#, options: .regularExpression) != nil
      && model.range(of: #"^gemini-3-flash-(?:agent(?:-[ab])?|[ab])$"#, options: .regularExpression) == nil
  }

  // MARK: SQLite

  private static func percentEncoded(_ path: String) -> String {
    path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))) ?? path
  }

  private static func rows<T>(_ db: OpaquePointer, _ sql: String, _ map: (OpaquePointer) -> T) -> [T] {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
    defer { sqlite3_finalize(stmt) }
    var result: [T] = []
    while sqlite3_step(stmt) == SQLITE_ROW { result.append(map(stmt)) }
    return result
  }

  private static func text(_ stmt: OpaquePointer, _ column: Int32) -> String {
    sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? ""
  }

  private static func blob(_ stmt: OpaquePointer, _ column: Int32) -> [UInt8]? {
    let count = Int(sqlite3_column_bytes(stmt, column))
    guard count > 0, let pointer = sqlite3_column_blob(stmt, column) else { return nil }
    return Array(UnsafeRawBufferPointer(start: pointer, count: count))
  }
}

// MARK: - Protobuf, without a schema

/// A decoded protobuf message: numbers and length-delimited bytes by field number. Fixed-width
/// fields are skipped; nothing here uses them.
struct Proto {
  private var ints: [Int: [Int]] = [:]
  private var bytes: [Int: [ArraySlice<UInt8>]] = [:]

  static let empty = Proto()
  private init() {}

  init?(_ data: [UInt8]) { self.init(data[...]) }

  init?(_ data: ArraySlice<UInt8>) {
    var offset = data.startIndex
    func varint() -> UInt64? {
      var value: UInt64 = 0, shift: UInt64 = 0
      while offset < data.endIndex, shift < 64 {
        let byte = data[offset]
        offset += 1
        value |= UInt64(byte & 0x7F) << shift
        if byte < 0x80 { return value }
        shift += 7
      }
      return nil
    }
    while offset < data.endIndex {
      guard let tag = varint() else { return nil }
      let number = Int(tag >> 3)
      guard number > 0 else { return nil }
      switch tag & 7 {
      case 0:
        guard let value = varint() else { return nil }
        ints[number, default: []].append(value > UInt64(Int.max) ? Int.max : Int(value))
      case 1, 5:
        let width = tag & 7 == 1 ? 8 : 4
        guard data.endIndex - offset >= width else { return nil }
        offset += width
      case 2:
        guard let length = varint(), length <= UInt64(data.endIndex - offset) else { return nil }
        bytes[number, default: []].append(data[offset..<offset + Int(length)])
        offset += Int(length)
      default:
        return nil
      }
    }
  }

  func int(_ field: Int) -> Int? { ints[field]?.first }
  func bytesAll(_ field: Int) -> [ArraySlice<UInt8>] { bytes[field] ?? [] }
  func message(_ field: Int) -> Proto? { bytes[field]?.first.flatMap { Proto($0) } }

  func text(_ field: Int) -> String? {
    guard let raw = bytes[field]?.first else { return nil }
    return String(bytes: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
