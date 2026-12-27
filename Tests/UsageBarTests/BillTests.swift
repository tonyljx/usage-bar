import XCTest
@testable import UsageBar

final class BillTests: XCTestCase {
  /// 2026-12-22 21:30, in whatever time zone the tests run.
  private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 21, minute: 30))!
  private let prices = try! PriceTable(litellm: Data(#"{"gemini-4-neon":{"input_cost_per_token":0.001,"output_cost_per_token":0.002}}"#.utf8))

  private func day(_ offset: Int) -> Date { BillBook.day(offset, from: now) }
  private func key(_ offset: Int) -> String { BillBook.keyFormatter.string(from: day(offset)) }

  private func call(_ model: String, at date: Date, input: Int) -> AgyCall {
    AgyCall(timestamp: date.timeIntervalSince1970 * 1000, model: model, modelId: 0, keys: [], uncached: input, cached: 0,
            cacheWrite: 0, output: 0, modelQuality: 4, timeQuality: 2)
  }

  /// `codexbar cost` JSON: provider → day offset → model → cost (100 tokens per dollar).
  private func report(_ providers: [String: [Int: [String: Double]]]) -> Data {
    try! JSONSerialization.data(withJSONObject: providers.map { id, days in
      ["provider": id, "daily": days.map { offset, models in
        ["date": key(offset), "modelBreakdowns": models.map { ["modelName": $0.key, "cost": $0.value, "totalTokens": $0.value * 100] as [String: Any] }] as [String: Any]
      }] as [String: Any]
    })
  }

  private func book(_ report: Data?, _ calls: [AgyCall] = []) -> BillBook {
    BillBook(report: report, antigravity: calls, prices: prices, pricesCheckedAt: nil, now: now)
  }

  func testEachDayHasItsOwnBill() {
    let book = book(report(["claude": [0: ["claude-opus-5-5": 5], -1: ["claude-opus-5-5": 300, "claude-sonnet-5-5": 7]],
                            "codex": [-1: ["gpt-6.2-sol": 100]]]))
    XCTAssertEqual(book.bill(for: .today).total, 5)
    let yesterday = book.bill(for: .yesterday(now: now))
    XCTAssertEqual(yesterday.services.map(\.id), ["claude", "codex"])
    XCTAssertEqual(yesterday.services[0].lines.map(\.model), ["claude-opus-5-5", "claude-sonnet-5-5"])
    XCTAssertEqual(yesterday.total, 407)
    XCTAssertFalse(yesterday.isSummary)
    XCTAssertTrue(book.bill(for: .day(day(-2))).isEmpty)
    XCTAssertTrue(book.bill(for: .day(day(-40))).isEmpty)
  }

  func testAntigravityCallsSplitAtLocalMidnight() {
    let midnight = day(0)
    let book = book(nil, [call("gemini-4-neon-r", at: midnight.addingTimeInterval(-1), input: 1000),
                          call("gemini-4-neon", at: midnight, input: 3000),
                          call("orchestrator", at: midnight.addingTimeInterval(60), input: 50)])
    XCTAssertEqual(book.bill(for: .yesterday(now: now)).total, 1, accuracy: 1e-9)
    let today = book.bill(for: .today)
    XCTAssertEqual(today.services.first?.lines, [Bill.Line(model: "gemini-4-neon", tokens: 3000, cost: 3),
                                                 Bill.Line(model: "orchestrator", tokens: 50, cost: nil)])
  }

  func testNeonSBorrowsNeonsPriceUntilItHasItsOwn() throws {
    let calls = [call("gemini-4-neon-s", at: day(0), input: 1000), call("gemini-4-neon", at: day(0), input: 3000)]
    let bill = book(nil, calls).bill(for: .today)
    XCTAssertEqual(bill.services.first?.lines, [Bill.Line(model: "gemini-4-neon", tokens: 3000, cost: 3),
                                                Bill.Line(model: "gemini-4-neon-s", tokens: 1000, cost: 1, borrowedPrice: true)])
    XCTAssertTrue(bill.hasBorrowedPrice)
    XCTAssertTrue(book(nil, calls).bill(for: .range(7)).hasBorrowedPrice)

    var off = prices
    off.neonSAsNeon = false
    XCTAssertNil(off.rate(for: "gemini-4-neon-s"))
    XCTAssertNil(prices.rate(for: "gemini-4-carbon-s"))

    let listed = try PriceTable(litellm: Data(#"{"gemini-4-neon":{"input_cost_per_token":1,"output_cost_per_token":2},"gemini/gemini-4-neon-s":{"input_cost_per_token":5,"output_cost_per_token":6}}"#.utf8))
    XCTAssertEqual(listed.rate(for: "gemini-4-neon-s")?.input, 5)
    XCTAssertNil(listed.standIn(for: "gemini-4-neon-s"))
  }

  func testSummariesAddUpTheirDaysTodayIncluded() {
    let book = book(report(["claude": [0: ["claude-opus-5-5": 1], -6: ["claude-opus-5-5": 10], -7: ["claude-opus-5-5": 100],
                                       -29: ["claude-opus-5-5": 1000], -30: ["claude-opus-5-5": 9999]]]))
    let week = book.bill(for: .range(7)), month = book.bill(for: .range(30))
    XCTAssertEqual(week.total, 11)
    XCTAssertEqual(week.days.count, 7)
    XCTAssertEqual(week.usedDays, 2)
    XCTAssertEqual(week.averageDay, 5.5)
    XCTAssertEqual(week.peakDay?.date, day(-6))
    XCTAssertEqual(month.total, 1111)
    XCTAssertEqual(month.days.map(\.total).reduce(0, +), month.total)
    XCTAssertEqual(month.days.first?.date, day(-29))
    XCTAssertEqual(month.days.last?.date, day(0))
    XCTAssertEqual(month.modelCount, 1)
  }

  func testSummaryFoldsSmallModelsButDaysDoNot() {
    let five = ["a": 50.0, "b": 40, "c": 30, "d": 2, "e": 1]
    let book = book(report(["codex": [0: five, -1: five], "claude": [0: ["w": 4, "x": 3, "y": 2, "z": 1]]]))
    let bill = book.bill(for: .range(7))
    let codex = bill.services[0], claude = bill.services[1]
    XCTAssertEqual(codex.lines.map(\.name), ["a", "b", "c", "其余 2 个模型"])
    XCTAssertEqual(codex.lines.last?.cost, 6)
    XCTAssertEqual(codex.lines.last?.folded.map(\.model), ["d", "e"])
    XCTAssertEqual(claude.lines.map(\.model), ["w", "x", "y", "z"]) // four fit as they are
    XCTAssertEqual(bill.modelCount, 9)
    XCTAssertEqual(bill.total, 256)
    XCTAssertEqual(book.bill(for: .today).services[0].lines.count, 5)
  }

  func testFoldedModelsWithoutAnyPriceStayUnpriced() {
    let calls = ["gemini-4-neon", "u1", "u2", "u3", "u4"].enumerated().map { call($1, at: day(0), input: 1000 - $0) }
    let last = book(nil, calls).bill(for: .range(30)).services[0].lines.last
    XCTAssertEqual(last?.folded.map(\.model), ["u3", "u4"])
    XCTAssertNil(last?.cost)
  }

  func testScopes() {
    XCTAssertEqual(BillScope.on(now, now: now), .today)
    XCTAssertEqual(BillScope.on(day(-1).addingTimeInterval(3600), now: now), .yesterday(now: now))
    XCTAssertEqual(BillScope(argument: "yesterday", now: now)?.title(now: now), "昨日账单")
    XCTAssertEqual(BillScope(argument: "2026-12-16", now: now)?.title(now: now), "12月16日账单")
    XCTAssertEqual(BillScope(argument: "2026-12-22", now: now), .today)
    XCTAssertEqual(BillScope(argument: "30", now: now)?.title(now: now), "近 30 天账单")
    XCTAssertNil(BillScope(argument: "--open", now: now))
    XCTAssertTrue(BillScope.range(7).includesToday)
    XCTAssertFalse(BillScope.yesterday(now: now).includesToday)
  }

  func testShareBarKeepsToItsWidth() {
    for values in [[423.83, 2.33, 0.18], [1, 1, 1], [5], [100, 0.01, 0.01, 0.01]] as [[Double]] {
      let widths = MixBar.widths(values, in: 300)
      XCTAssertEqual(widths.reduce(0, +), 300, accuracy: 0.01)
      XCTAssertGreaterThanOrEqual(widths.min()!, 3)
    }
    XCTAssertEqual(MixBar.widths([], in: 300), [])
  }

  func testCalendarMonths() {
    let december = BillMonth(containing: now)
    XCTAssertEqual(december.weeks.first, [nil, 1, 2, 3, 4, 5, 6].enumerated().map { _, n in n.map { december.date($0) } })
    XCTAssertEqual(december.weeks.count, 5)
    XCTAssertTrue(december.weeks.allSatisfy { $0.count == 7 })
    XCTAssertEqual(december.title, "2026年12月")
    XCTAssertEqual(december.moved(by: -1).title, "2026年11月")
    XCTAssertEqual(BillMonth(containing: day(-29)).moved(by: 1), december)
    XCTAssertEqual(december.moved(by: 1).title, "2027年1月")
  }
}
