import XCTest
@testable import UsageBar

final class ClaudeLocalUsageTests: XCTestCase {
  private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
  private let now = ISO8601DateFormatter().date(from: "2026-12-16T05:10:00Z")!

  private let line = Data(#"""
    {"at":1797397668,"rate_limits":{"five_hour":{"used_percentage":8,"resets_at":1797411600},
     "seven_day":{"used_percentage":1,"resets_at":1797559200}}}
    """#.utf8)

  private func claudeJSON(account: String = "a1", fetched: String = "1797396736163") -> Data {
    Data(#"""
      {"oauthAccount":{"accountUuid":"a1"},
       "cachedUsageUtilization":{"fetchedAtMs":\#(fetched),"accountUuid":"\#(account)","utilization":{
         "five_hour":{"utilization":5,"utilization_precise":4.4,"resets_at":"2026-12-16T09:00:00.058117+00:00"},
         "seven_day":{"utilization":1,"utilization_precise":0.2,"resets_at":"2026-12-18T02:00:00.058138+00:00"},
         "limits":[
           {"kind":"session","percent":5,"resets_at":"2026-12-16T09:00:00.058117+00:00"},
           {"kind":"weekly_scoped","percent":0,"percent_precise":0,"resets_at":"2026-12-18T02:00:00+00:00",
            "scope":{"model":{"id":null,"display_name":"Fable"}},"scope_key":"fable"}]}}}
      """#.utf8)
  }

  func testStatusLine() throws {
    let reading = try XCTUnwrap(ClaudeLocalUsage.statusLine(line, now: now))
    XCTAssertEqual(reading.at, Date(timeIntervalSince1970: 1797397668))
    XCTAssertEqual(reading.windows.map(\.id), ["primary", "secondary"])
    XCTAssertEqual(reading.windows.map(\.label), ["5 小时", "7 天"])
    XCTAssertEqual(reading.windows.map(\.used), [8, 1])
    XCTAssertEqual(reading.windows.map(\.resetsAt), [date("2026-12-16T09:00:00Z"), date("2026-12-18T02:00:00Z")])
  }

  func testClaudeJSONWithFableAndFractionalDates() throws {
    let reading = try XCTUnwrap(ClaudeLocalUsage.claudeJSON(claudeJSON(), now: now))
    XCTAssertEqual(reading.windows.map(\.id), ["primary", "secondary", "fable"])
    XCTAssertEqual(reading.windows.map(\.label), ["5 小时", "7 天", "Fable 7 天"])
    XCTAssertEqual(reading.windows.map(\.used), [4.4, 0.2, 0])
    XCTAssertEqual(reading.windows[0].resetsAt?.timeIntervalSince1970 ?? 0, date("2026-12-16T09:00:00Z").timeIntervalSince1970, accuracy: 1)
    XCTAssertFalse(reading.windows[2].idle)
  }

  func testOtherAccountIsIgnored() {
    XCTAssertNil(ClaudeLocalUsage.claudeJSON(claudeJSON(account: "someone-else"), now: now))
  }

  func testNewerStatusLineKeepsFableFromClaudeJSON() throws {
    let merged = try XCTUnwrap(ClaudeLocalUsage.merge(statusLine: ClaudeLocalUsage.statusLine(line, now: now),
                                                      cached: ClaudeLocalUsage.claudeJSON(claudeJSON(), now: now)))
    XCTAssertEqual(merged.at, Date(timeIntervalSince1970: 1797397668))
    XCTAssertEqual(merged.windows.map(\.id), ["primary", "secondary", "fable"])
    XCTAssertEqual(merged.windows.map(\.used), [8, 1, 0])
  }

  func testNewerClaudeJSONWins() throws {
    let merged = try XCTUnwrap(ClaudeLocalUsage.merge(statusLine: ClaudeLocalUsage.statusLine(line, now: now),
                                                      cached: ClaudeLocalUsage.claudeJSON(claudeJSON(fetched: "1797397750000"), now: now)))
    XCTAssertEqual(merged.windows.map(\.used), [4.4, 0.2, 0])
  }

  func testLocalOnlyUsesStatusLineWithMatchingLoginAndWeeklyReset() throws {
    let valid = try XCTUnwrap(ClaudeLocalUsage.local(claudeJSON(), line: line, now: now))
    XCTAssertEqual(valid.reading?.windows.map(\.used), [8, 1, 0])
    let wrongWeek = Data(String(decoding: line, as: UTF8.self).replacingOccurrences(of: "1797559200", with: "1797562800").utf8)
    let invalid = try XCTUnwrap(ClaudeLocalUsage.local(claudeJSON(), line: wrongWeek, now: now))
    XCTAssertEqual(invalid.reading?.windows.map(\.used), [4.4, 0.2, 0])
    XCTAssertNil(ClaudeLocalUsage.local(claudeJSON(account: "different"), line: line, now: now)?.reading)
    XCTAssertNil(ClaudeLocalUsage.local(Data("{}".utf8), line: line, now: now)?.reading)
  }

  func testFutureTimestampCannotSuppressAutomaticRefresh() {
    XCTAssertNil(ClaudeLocalUsage.claudeJSON(claudeJSON(fetched: "1797400000000"), now: now))
  }

  func testPassedResetStartsOver() throws {
    let later = date("2026-12-16T10:00:00Z")
    let reading = try XCTUnwrap(ClaudeLocalUsage.statusLine(line, now: later))
    XCTAssertEqual(reading.windows[0].used, 0)
    XCTAssertNil(reading.windows[0].resetsAt)
    XCTAssertTrue(reading.windows[0].idle)
    XCTAssertEqual(reading.windows[1].used, 1)
  }
}
