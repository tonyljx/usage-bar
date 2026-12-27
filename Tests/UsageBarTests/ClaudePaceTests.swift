import XCTest
@testable import UsageBar

final class ClaudePaceTests: XCTestCase {
  private let measured = "2026-12-12T18:13:03Z"

  private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

  func testServeRestoresBothComparisonsAlongsideFable() throws {
    let data = Data(#"""
      [{"provider":"claude","usage":{
        "updatedAt":"2026-12-12T18:13:03Z",
        "primary":{"resetDescription":"Resets3:10am(Asia/Taipei)·3h59mof5h","usedPercent":2,"windowMinutes":300},
        "secondary":{"resetDescription":"ResetsDec19at5am(Asia/Taipei)·day1of7","usedPercent":7,"windowMinutes":10080},
        "extraRateWindows":[{"id":"fable","title":"Fable only","window":{
          "resetsAt":"2026-12-18T21:00:00Z","usedPercent":0,"windowMinutes":10080
        }}]
      }}]
      """#.utf8)
    let provider = try XCTUnwrap(CodexBarParsing.providers(fromCLI: data, now: date(measured)).first)
    let windows = provider.windows
    XCTAssertEqual(windows.map(\.id), ["primary", "secondary", "fable"])
    XCTAssertEqual(windows.map(\.used), [2, 7, 0])
    XCTAssertEqual(windows.map(\.resetsAt), [date("2026-12-12T19:10:00Z"), date("2026-12-18T21:00:00Z"),
                                           date("2026-12-18T21:00:00Z")])
    XCTAssertEqual(windows.map { $0.expected.map(Format.percent) }, [81, 13, 13])
    XCTAssertEqual(windows.map { $0.pace?.text }, ["很充裕", "稳", "稳"])
    XCTAssertEqual(provider.binding?.id, "secondary")
  }

  func testWidgetUsesTheReportedZoneAcrossMidnightAndNewYear() throws {
    let data = Data(#"""
      {"entries":[{"provider":"claude","updatedAt":"2026-12-31T15:30:00Z",
        "primary":{"resetDescription":"Resets 12:15 AM (Asia/Taipei) · 4h15m of 5h","usedPercent":12,"windowMinutes":300},
        "secondary":{"resetDescription":"Resets Jan 3 at 12pm (Asia/Taipei)","usedPercent":30,"windowMinutes":10080},
        "usageRows":[{"id":"primary","title":"Session"},{"id":"secondary","title":"Weekly"}]
      }]}
      """#.utf8)
    let snapshot = try CodexBarParsing.snapshot(from: data, now: date("2026-12-31T15:45:00Z"))
    let windows = try XCTUnwrap(snapshot.providers.first).windows
    XCTAssertEqual(windows.map(\.resetsAt), [date("2026-12-31T16:15:00Z"), date("2027-01-03T04:00:00Z")])
    XCTAssertEqual(windows.first?.expected, 90)
  }

  private func session(_ description: String, provider: String = "claude", now: String? = nil,
                       reset: String? = nil, expected: Double? = nil) throws -> QuotaWindow {
    var window: [String: Any] = ["resetDescription": description, "usedPercent": 2, "windowMinutes": 300]
    window["resetsAt"] = reset
    var entry: [String: Any] = ["provider": provider, "usage": ["updatedAt": measured, "primary": window]]
    if let expected { entry["pace"] = ["primary": ["expectedUsedPercent": expected]] }
    let data = try JSONSerialization.data(withJSONObject: entry)
    return try XCTUnwrap(CodexBarParsing.providers(fromCLI: data, now: date(now ?? measured)).first?.windows.first)
  }

  func testStructuredFieldsWinAndOtherProvidersAreUntouched() throws {
    let text = "Resets3:10am(Asia/Taipei)"
    let window = try session(text, reset: "2026-12-12T19:20:00Z", expected: 42)
    XCTAssertEqual(window.resetsAt, date("2026-12-12T19:20:00Z"))
    XCTAssertEqual(window.expected, 42)
    XCTAssertNil(try session(text, provider: "codex").resetsAt)
    XCTAssertNil(try session(text, reset: "1970-01-01T00:00:00Z").resetsAt)
  }

  func testExpiredCacheDoesNotStartAnotherSession() throws {
    let window = try session("Resets3:10am(Asia/Taipei)", now: "2026-12-13T18:15:00Z")
    XCTAssertNil(window.resetsAt)
    XCTAssertNil(window.pace)
  }

  func testUnreliableDescriptionsLeaveTheUsageAlone() throws {
    for text in ["unknown", "Resets3:10am(Invalid/Zone)", "Resets13:10am(Asia/Taipei)",
                 "Resets3:70am(Asia/Taipei)", "Resets9pm(Asia/Taipei)", "ResetsFeb30at5am(Asia/Taipei)"] {
      let window = try session(text)
      XCTAssertEqual(window.used, 2)
      XCTAssertNil(window.resetsAt, text)
      XCTAssertNil(window.expected, text)
    }
  }
}
