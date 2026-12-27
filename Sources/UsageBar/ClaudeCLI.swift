import Darwin
import Foundation

/// The same two control messages the Claude Agent SDK sends for its experimental usage query.
/// No user message, conversation, API key or OAuth token passes through UsageBar.
enum ClaudeCLI {
  static func path() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
            "\(home)/.claude/local/claude"].first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  enum Failure: LocalizedError {
    case unavailable, timeout, accountChanged, noLimits

    var errorDescription: String? {
      switch self {
      case .unavailable: return "无法查询额度，请检查 Claude Code 版本和登录状态"
      case .timeout: return "Claude Code 查询超时"
      case .accountChanged: return "Claude Code 账号已变化，请重新刷新"
      case .noLimits: return "Claude Code 未返回订阅额度，请检查登录状态"
      }
    }
  }

  /// Run off the main thread. Close stdin on every exit, even if an older CLI ignores get_usage.
  static func query(path: String, email: String?, timeout: TimeInterval = 15) throws -> ClaudeLocalUsage.Reading {
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.currentDirectoryURL = FileManager.default.temporaryDirectory
    process.arguments = ["--print", "--input-format", "stream-json", "--output-format", "stream-json",
                         "--verbose", "--safe-mode", "--no-session-persistence", "--strict-mcp-config",
                         "--no-chrome", "--disable-slash-commands", "--tools", ""]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let writer = input.fileHandleForWriting
    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    do { try process.run() } catch { throw Failure.unavailable }
    defer {
      try? writer.close()
      // A normal CLI exits on EOF. Bound the lifetime of a stuck child without blocking the UI.
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
        if process.isRunning { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
          if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
      }
    }

    typealias JSON = [String: Any]
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    let reader = output.fileHandleForReading
    var pending = Data()
    var buffer = [UInt8](repeating: 0, count: 32768)
    func request(_ payload: JSON) throws -> JSON {
      let id = UUID().uuidString
      var data = try JSONSerialization.data(withJSONObject: ["type": "control_request", "request_id": id, "request": payload])
      data.append(0x0a)
      do { try writer.write(contentsOf: data) } catch { throw Failure.unavailable }

      // Replies can span reads and unrelated system events can precede the matching response.
      while true {
        let left = deadline - ProcessInfo.processInfo.systemUptime
        guard left > 0 else { throw Failure.timeout }
        if let newline = pending.firstIndex(of: 0x0a) {
          let line = pending[..<newline]
          pending.removeSubrange(...newline)
          guard let object = try? JSONSerialization.jsonObject(with: line) as? JSON,
                object["type"] as? String == "control_response",
                let envelope = object["response"] as? JSON, envelope["request_id"] as? String == id else { continue }
          guard envelope["subtype"] as? String == "success", let result = envelope["response"] as? JSON else {
            throw Failure.unavailable
          }
          return result
        }
        guard pending.count < 4 * 1024 * 1024 else { throw Failure.unavailable }
        var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&fd, 1, Int32(ceil(left * 1000)))
        if ready < 0, errno == EINTR { continue }
        if ready == 0 { throw Failure.timeout }
        guard ready > 0 else { throw Failure.unavailable }
        // A FileHandle read(upToCount:) can wait for a full buffer on macOS. A single read
        // returns the available bytes while Claude is waiting for the next control request.
        let count = Darwin.read(reader.fileDescriptor, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { throw Failure.unavailable }
        pending.append(contentsOf: buffer.prefix(count))
      }
    }

    let initialization = try request(["subtype": "initialize", "hooks": JSON(), "sdkMcpServers": [String]()])
    let account = initialization["account"] as? JSON
    if let email, (account?["email"] as? String)?.lowercased() != email.lowercased() {
      throw Failure.accountChanged
    }
    let response = try request(["subtype": "get_usage", "skip_behaviors": true])
    guard let reading = ClaudeLocalUsage.response(response, now: Date()) else { throw Failure.noLimits }
    return reading
  }
}
