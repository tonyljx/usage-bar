import XCTest
@testable import UsageBar

/// A local stand-in for the two-message exchange. Tests never start the user's Claude Code.
final class ClaudeCLITests: XCTestCase {
  private func query(_ second: String, email: String = "test@example.org", timeout: TimeInterval = 3) throws -> ClaudeLocalUsage.Reading {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("claude")
    let body = #"""
      #!/bin/sh
      set -eu
      for flag in --safe-mode --strict-mcp-config --no-session-persistence; do
        case " $* " in *" $flag "*) ;; *) exit 2 ;; esac
      done
      request() {
        IFS= read -r raw
        case "$raw" in *'"type":"control_request"'*) ;; *) exit 3 ;; esac
        case "$raw" in *\"subtype\":\"$1\"*) ;; *) exit 4 ;; esac
        id=$(printf '%s' "$raw" | /usr/bin/sed -E 's/.*"request_id":"([^"]+)".*/\1/')
      }
      request initialize
      printf '%s\n' '{"type":"system"}' '{"type":"control_response","response":{"request_id":"unrelated","subtype":"error"}}'
      printf '{"type":"control_response","response":{"request_id":"%s","subtype":"success","response":{"account":{"email":"TEST@example.org"}}}}\n' "$id"
      request get_usage
      case "$raw" in *'"skip_behaviors":true'*) ;; *) exit 5 ;; esac
      \#(second)
      """#
    try body.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return try ClaudeCLI.query(path: script.path, email: email, timeout: timeout)
  }

  func testControlProtocolWithSplitResponseAndNoEOF() throws {
    let result = try query(#"""
      printf '{"type":"control_response","response":{"request_id":"%s",' "$id"
      /bin/sleep 0.04
      printf '%s\n' '"subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization_precise":9.6},"seven_day":{"utilization":4}}}}}'
      IFS= read -r unexpected
      """#)
    XCTAssertEqual(result.windows.map(\.used), [9.6, 4])
  }

  func testAccountMismatchStopsBeforeQuery() {
    XCTAssertThrowsError(try query("exit 6", email: "another@example.org")) { error in
      XCTAssertEqual(error as? ClaudeCLI.Failure, .accountChanged)
    }
  }

  func testTimeoutWhileWaitingForRestOfLine() {
    let start = Date()
    XCTAssertThrowsError(try query("printf '{'; IFS= read -r unexpected", timeout: 0.25)) { error in
      XCTAssertEqual(error as? ClaudeCLI.Failure, .timeout)
    }
    XCTAssertLessThan(Date().timeIntervalSince(start), 2)
  }

  func testUnknownCommandOrPrematureEOF() {
    for command in [#"printf '{"type":"control_response","response":{"request_id":"%s","subtype":"error","error":"internal detail"}}\n' "$id""#, "exit 1"] {
      XCTAssertThrowsError(try query(command)) { error in
        XCTAssertEqual(error as? ClaudeCLI.Failure, .unavailable)
        XCTAssertFalse(error.localizedDescription.contains("internal detail"))
      }
    }
  }
}
