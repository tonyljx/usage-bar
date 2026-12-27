import AppKit
import Foundation

/// Where the numbers come from. There is only ever one fetcher:
/// - CodexBar.app is running → read the snapshot it writes after each refresh; we send nothing.
/// - It is not → run `codexbar serve` ourselves (one process, cached, 5-minute TTL) and ask it.
enum DataMode: Equatable {
  case codexBarApp
  case serve
  case unavailable(String)

  var label: String {
    switch self {
    case .codexBarApp: return "读取 CodexBar"
    case .serve: return "codexbar serve"
    case .unavailable: return "未连接"
    }
  }
}

enum CodexBarApp {
  static let bundleID = "com.steipete.codexbar"

  static var isRunning: Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
  }

  static var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

  /// The newest `widget-snapshot.json` among CodexBar's app-group containers.
  static func snapshotURL() -> URL? {
    let fm = FileManager.default
    let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Group Containers")
    let groups = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
    return groups
      .filter { $0.hasSuffix("com.steipete.codexbar") }
      .map { root.appendingPathComponent($0).appendingPathComponent("widget-snapshot.json") }
      .filter { fm.fileExists(atPath: $0.path) }
      .max { modified($0) < modified($1) }
  }

  static func modified(_ url: URL) -> Date {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
  }

  /// The CLI ships inside CodexBar.app; Settings → Advanced → Install CLI also links it onto PATH.
  static func cliPath() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var candidates = ["/opt/homebrew/bin/codexbar", "/usr/local/bin/codexbar"]
    if let app = appURL { candidates.append(app.appendingPathComponent("Contents/Helpers/CodexBarCLI").path) }
    candidates += ["/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI", "\(home)/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }
}

enum Shell {
  struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// Runs a command through the login shell, so provider CLIs on the user's PATH are found
  /// (a menu-bar app otherwise starts with a bare PATH).
  static func login(_ command: String, timeout: TimeInterval = 60) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { continuation.resume(throwing: error); return }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        continuation.resume(returning: data)
      }
    }
  }

  static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// Owns the `codexbar serve` child process. It binds to 127.0.0.1 only.
@MainActor
final class ServeRunner {
  static let port = 18431
  private var process: Process?
  private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 90
    config.timeoutIntervalForResource = 120
    return URLSession(configuration: config)
  }()

  private var base: URL { URL(string: "http://127.0.0.1:\(Self.port)")! }

  func healthy() async -> Bool {
    var request = URLRequest(url: base.appendingPathComponent("health"))
    request.timeoutInterval = 1.5
    guard let (_, response) = try? await session.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
  }

  func ensureRunning(cli: String) async throws {
    if await healthy() { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    // `exec` replaces the shell, so terminating this process stops the server itself.
    process.arguments = ["-lc", "exec \(Shell.quote(cli)) serve --port \(Self.port) --refresh-interval 300 --request-timeout 75"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    self.process = process
    for _ in 0..<40 {
      try await Task.sleep(nanoseconds: 250_000_000)
      if await healthy() { return }
      if !process.isRunning { break }
    }
    throw Shell.Failure(message: "codexbar serve 没有启动起来")
  }

  /// Stops our server, and one a previous run of this app may have left behind.
  func stop() {
    process?.terminate()
    process = nil
    let cleanup = Process()
    cleanup.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    cleanup.arguments = ["-f", "serve --port \(Self.port) "]
    try? cleanup.run()
  }

  /// One provider at a time: a slow probe (Claude takes ~14 s) then cannot time the others out.
  /// `force` asks serve for a new measurement; otherwise its 5-minute cache answers.
  func usage(provider: String, force: Bool) async throws -> Data {
    var components = URLComponents(url: base.appendingPathComponent("usage"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "provider", value: provider)] + (force ? [URLQueryItem(name: "refresh", value: "1")] : [])
    let (data, response) = try await session.data(from: components.url!)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw Shell.Failure(message: "codexbar serve 返回 \((response as? HTTPURLResponse)?.statusCode ?? 0)")
    }
    return data
  }
}

enum CodexBarCLI {
  /// Every provider in the user's order, with its on/off switch. Reads config only; contacts no service.
  static func providers(cli: String) async throws -> [(id: String, enabled: Bool)] {
    let data = try await Shell.login("\(Shell.quote(cli)) config providers --json", timeout: 20)
    let list = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    // CodexBar 0.60 names the field `provider`; older versions used `id`.
    return list.compactMap { entry in
      (entry["provider"] ?? entry["id"]).flatMap { $0 as? String }.map { ($0, (entry["enabled"] as? Bool) == true) }
    }
  }

  /// Token cost of Claude and Codex from their local session logs (`both`): no network. Plain
  /// `codexbar cost` would also ask Cursor's web dashboard, a second fetcher, so it is not used.
  /// `refresh` rescans the logs (about 5 s); without it CodexBar answers from its cached scan,
  /// which can miss the last minutes.
  static func costReport(cli: String, refresh: Bool) async -> Data? {
    let data = try? await Shell.login("\(Shell.quote(cli)) cost --provider both --format json\(refresh ? " --refresh" : "")", timeout: 90)
    return data?.isEmpty == false ? data : nil
  }
}

/// Antigravity's own CLI. Its `usage` is the clean quota summary (Gemini / Claude-GPT × 5 h / weekly)
/// that CodexBar only sometimes returns: at other times CodexBar falls back to one identical row
/// per model. So Antigravity comes from here, and is switched off in CodexBar to keep one fetcher.
enum AgyCLI {
  static func path() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return ["\(home)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
      .first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  /// One quota query to Google, as the user typing `agy usage` would make.
  static func usage(cli: String) async throws -> Data {
    let data = try await Shell.login("\(Shell.quote(cli)) usage --json", timeout: 60)
    guard !data.isEmpty else { throw Shell.Failure(message: "agy usage 没有返回数据") }
    return data
  }
}
