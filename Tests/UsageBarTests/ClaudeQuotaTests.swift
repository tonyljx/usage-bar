import XCTest
@testable import UsageBar

final class ClaudeQuotaTests: XCTestCase {
  private let now = ISO8601DateFormatter().date(from: "2026-12-24T05:01:21Z")!
  private let login = ClaudeLocalUsage.Account(id: "a1", organization: "org", email: "a@example.org")

  private func sample(_ at: Date) -> ClaudeLocalUsage.Reading {
    ClaudeLocalUsage.response(["rate_limits_available": true, "rate_limits": [
      "five_hour": ["utilization": 10, "utilization_precise": 9.6, "resets_at": "2026-12-24T09:30:00+00:00"],
      "seven_day": ["utilization": 4, "utilization_precise": 3.7, "resets_at": "2026-12-25T02:00:00Z"],
      "limits": [["kind": "weekly_scoped", "scope_key": "fable", "percent": 0,
                  "scope": ["model": ["display_name": "Fable"]], "resets_at": "2026-12-25T02:00:00Z"]],
      "model_scoped": [["display_name": "Fable", "utilization": 0], ["display_name": "Sonnet", "utilization": 2]]
    ]], now: at)!
  }

  private func initial() -> ClaudeQuota {
    var state = ClaudeQuota()
    state.update(.init(account: login, plan: "Max 5x", reading: sample(now)), now: now)
    return state
  }

  func testStandaloneProviderWithPreciseNumbersAndNoDuplicateModels() throws {
    let state = initial()
    let list = state.applying(to: [], now: now, hasCLI: true)
    let provider = try XCTUnwrap(list.first)
    XCTAssertEqual(provider.id, "claude")
    XCTAssertTrue(provider.measured)
    XCTAssertEqual(provider.plan, "Max 5x")
    XCTAssertEqual(provider.windows.map(\.id), ["primary", "secondary", "fable", "sonnet"])
    XCTAssertEqual(provider.windows.map(\.used), [9.6, 3.7, 0, 2])
    XCTAssertEqual(provider.binding?.remaining, 90.4)
    XCTAssertNotNil(provider.binding?.expected)
    XCTAssertNotNil(provider.binding?.pace)
    XCTAssertEqual(provider.updatedAt, now)
    XCTAssertNil(provider.cacheWarning)
  }

  func testCodexBarOffForClaudeOrUsingAnotherAccount() {
    let state = initial()
    let codex = Provider(id: "codex", name: "Codex")
    let grok = Provider(id: "grok", name: "Grok")
    var other = Provider(id: "claude", name: "Claude", plan: "Wrong")
    other.updatedAt = now.addingTimeInterval(20)
    other.tokenCost = TokenCost(todayCost: 17)
    let missing = state.applying(to: [codex, grok], now: now, hasCLI: true)
    XCTAssertEqual(missing.map(\.id), ["codex", "claude", "grok"])
    let list = state.applying(to: [codex, other, grok], now: now, hasCLI: true)
    XCTAssertEqual(list.map(\.id), missing.map(\.id))
    XCTAssertEqual(list[1].updatedAt, now)
    XCTAssertEqual(list[1].plan, "Max 5x")
    XCTAssertEqual(list[1].tokenCost?.todayCost, 17)
    XCTAssertEqual(state.applying(to: list, now: now, hasCLI: true), list)
    XCTAssertEqual(ClaudeQuota().applying(to: [other], now: now, hasCLI: false), [other])
  }

  func testFreshnessManualAndBackoffAfterTimeout() throws {
    var state = initial()
    XCTAssertFalse(state.begin(force: false, now: now.addingTimeInterval(299)))
    XCTAssertTrue(state.begin(force: false, now: now.addingTimeInterval(300)))
    let later = now.addingTimeInterval(315)
    state.finish(.failure(ClaudeCLI.Failure.timeout), for: login, now: later)
    let cached = try XCTUnwrap(state.provider(now: later, hasCLI: true))
    XCTAssertTrue(cached.measured)
    XCTAssertEqual(cached.updatedAt, now)
    XCTAssertEqual(cached.cacheWarning, ClaudeCLI.Failure.timeout.localizedDescription)
    XCTAssertFalse(state.begin(force: false, now: later))
    XCTAssertTrue(state.begin(force: true, now: later))
    state.finish(.success(sample(later)), for: login, now: later)
    XCTAssertNil(state.provider(now: later, hasCLI: true)?.cacheWarning)
    state.update(.init(account: login, reading: sample(now)), now: later)
    XCTAssertEqual(state.reading?.at, later)
    XCTAssertFalse(state.begin(force: false, now: later))
  }

  func testChangedLoginDropsOldCacheAndLateQueryResponse() {
    var state = initial()
    let newLogin = ClaudeLocalUsage.Account(id: "a2", organization: "org", email: "other@example.org")
    state.update(.init(account: newLogin), now: now)
    state.finish(.success(sample(now)), for: login, now: now)
    XCTAssertNil(state.reading)
    state.finish(.failure(ClaudeCLI.Failure.noLimits), for: newLogin, now: now)
    XCTAssertFalse(state.provider(now: now, hasCLI: true)!.measured)
    state.update(.init(), now: now)
    XCTAssertNil(state.reading)
    XCTAssertNotNil(state.provider(now: now, hasCLI: true)?.error)
  }

  func testMismatchedCLIAccountCannotRestoreTheRejectedCache() {
    var state = initial()
    state.finish(.failure(ClaudeCLI.Failure.accountChanged), for: login, now: now)
    state.update(.init(account: login, reading: sample(now)), now: now)
    XCTAssertNil(state.reading)
    XCTAssertEqual(state.provider(now: now, hasCLI: true)?.error, ClaudeCLI.Failure.accountChanged.localizedDescription)
    state.finish(.success(sample(now)), for: login, now: now)
    XCTAssertTrue(state.provider(now: now, hasCLI: true)?.measured == true)
  }

  func testUpdatedClaudeCodeFileClearsFailureAndPostponesNextQuery() {
    var state = initial()
    XCTAssertTrue(state.begin(force: true, now: now))
    state.finish(.failure(ClaudeCLI.Failure.timeout), for: login, now: now)
    let later = now.addingTimeInterval(60)
    state.update(.init(account: login, reading: sample(later)), now: later)
    XCTAssertNil(state.provider(now: later, hasCLI: true)?.cacheWarning)
    XCTAssertFalse(state.due(at: now.addingTimeInterval(300)))
    XCTAssertTrue(state.due(at: later.addingTimeInterval(300)))
  }

  func testFailureAfterResetNeverCarriesOldPercentIntoANewWindow() throws {
    var state = initial()
    let later = now.addingTimeInterval(5 * 3600)
    state.finish(.failure(ClaudeCLI.Failure.timeout), for: login, now: later)
    let provider = try XCTUnwrap(state.provider(now: later, hasCLI: true))
    XCTAssertTrue(provider.windows.first!.idle)
    XCTAssertEqual(provider.binding?.id, "secondary")
    XCTAssertEqual(provider.updatedAt, now)
  }

  func testNoRatesAndInvalidPayloadsAreNotZeroUsage() {
    XCTAssertNil(ClaudeLocalUsage.response(["rate_limits_available": false, "rate_limits": ["five_hour": ["utilization": 0]]], now: now))
    for value in ["NaN", "-1", "bad"] {
      XCTAssertNil(ClaudeLocalUsage.response(["rate_limits_available": true, "rate_limits": ["five_hour": ["utilization": value]]], now: now))
    }
  }
}
