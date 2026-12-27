import XCTest
@testable import UsageBar

final class AntigravityBindingTests: XCTestCase {
  private func provider(gemini: String) throws -> Provider {
    try CodexBarParsing.antigravity(fromAgy: Data(#"""
      {"status":"SUCCESS","command":{"data":{"groups":[\#(gemini)
        {"name":"Claude and GPT models","buckets":[
          {"id":"3p-weekly","window":"weekly","remaining_fraction":0.2,"reset_time":"2099-01-03T00:00:00Z"},
          {"id":"3p-5h","window":"5h","remaining_fraction":1}]}]}}}
      """#.utf8))
  }

  func testShowsGeminiWeeklyEvenWhenOthersAreTighter() throws {
    let shown = try provider(gemini: #"""
      {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.98,"reset_time":"2099-01-03T00:00:00Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"2099-01-01T00:00:00Z"}]},
      """#)
    XCTAssertEqual(shown.windows.count, 4)
    XCTAssertEqual(shown.binding?.id, "gemini-weekly")
  }

  func testFallsBackToTightestWithoutGemini() throws {
    XCTAssertEqual(try provider(gemini: "").binding?.id, "3p-weekly")
  }
}
