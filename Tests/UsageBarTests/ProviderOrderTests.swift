import XCTest
@testable import UsageBar

final class ProviderOrderTests: XCTestCase {
  private let ids = ["codex", "claude", "grok", "antigravity"]

  private func arranged(_ order: ProviderOrder, _ visible: [String]) -> [String] {
    order.arranged(visible.map { Provider(id: $0, name: $0) }).map(\.id)
  }

  func testDefaultAndMovingInBothDirections() {
    let original = ProviderOrder()
    XCTAssertEqual(arranged(original, ids), ids)
    let right = original.moving("codex", to: 3, in: ids)
    XCTAssertEqual(right.ids, ["claude", "grok", "antigravity", "codex"])
    let restored = ProviderOrder(right.ids)
    XCTAssertEqual(arranged(restored, ids), right.ids)
    XCTAssertEqual(restored.moving("codex", to: 0, in: right.ids).ids, ids)
  }

  func testTemporaryDisappearanceAndNewService() {
    let order = ProviderOrder(ids)
    let visible = arranged(order, ["grok", "antigravity", "codex"])
    XCTAssertEqual(visible, ["codex", "grok", "antigravity"])
    let next = order.moving("antigravity", to: 0, in: visible)
    XCTAssertEqual(arranged(next, ids + ["cursor"]), ["antigravity", "claude", "codex", "grok", "cursor"])
    XCTAssertEqual(next.moving("cursor", to: 1, in: next.ids + ["cursor"]).ids,
                   ["antigravity", "cursor", "claude", "codex", "grok"])
  }

  func testNoOpOrInvalidDragDoesNotCaptureAnOrder() {
    let original = ProviderOrder()
    XCTAssertEqual(original.moving("grok", to: 2, in: ids), original)
    XCTAssertEqual(original.moving("missing", to: 0, in: ids), original)
    XCTAssertEqual(original.moving("claude", to: 8, in: ids), original)
    XCTAssertEqual(original.moving("claude", to: -1, in: ids), original)
    XCTAssertEqual(ProviderOrder(["claude", "claude", "codex"]).ids, ["claude", "codex"])
  }

  func testHalfPitchThresholdAndPreviewMatchEveryDrop() {
    for start in ids.indices {
      for dx in stride(from: -500, through: 500, by: 5) {
        let drag = TubeDrag(start: start, count: ids.count, pitch: 80, translation: CGFloat(dx))
        let order = ProviderOrder().moving(ids[start], to: drag.destination, in: ids)
        let final = arranged(order, ids)
        for index in ids.indices { XCTAssertEqual(final[drag.slot(for: index)], ids[index]) }
        XCTAssertTrue((-10...250).contains(drag.x))
      }
    }
    XCTAssertEqual(TubeDrag(start: 1, count: 4, pitch: 80, translation: 39).destination, 1)
    XCTAssertEqual(TubeDrag(start: 1, count: 4, pitch: 80, translation: 40).destination, 2)
    XCTAssertEqual(TubeDrag(start: 1, count: 4, pitch: 80, translation: -40).destination, 0)
    XCTAssertEqual(TubeDrag(start: 1, count: 4, pitch: 80, translation: 12).x, 92)
  }
}
