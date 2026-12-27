import Foundation

/// The order of the tubes is independent of fetch priority, quota urgency and billing.
struct ProviderOrder: Equatable {
  static let key = "providerOrder"
  let ids: [String]

  init(_ ids: [String] = []) {
    var seen = Set<String>()
    self.ids = ids.filter { seen.insert($0).inserted }
  }

  func arranged(_ providers: [Provider]) -> [Provider] {
    guard !ids.isEmpty else { return providers }
    let known = ids.compactMap { id in providers.first { $0.id == id } }
    return known + providers.filter { !ids.contains($0.id) }
  }

  /// Replace only the visible slots. A service temporarily absent during refresh keeps its place.
  func moving(_ id: String, to destination: Int, in visible: [String]) -> ProviderOrder {
    guard let start = visible.firstIndex(of: id), visible.indices.contains(destination),
          start != destination, Set(visible).count == visible.count else { return self }
    var moved = visible
    moved.insert(moved.remove(at: start), at: destination)
    let slots = ids + visible.filter { !ids.contains($0) }
    var upcoming = moved.makeIterator()
    return ProviderOrder(slots.map { visible.contains($0) ? (upcoming.next() ?? $0) : $0 })
  }
}

/// Keep the grabbed column under the pointer. Neighbors make space after half a column.
struct TubeDrag {
  let start: Int
  let count: Int
  let pitch: CGFloat
  let translation: CGFloat

  var destination: Int {
    min(count - 1, max(0, start + Int((translation / pitch).rounded())))
  }

  func slot(for index: Int) -> Int {
    if index == start { return destination }
    if start < index && index <= destination { return index - 1 }
    if destination <= index && index < start { return index + 1 }
    return index
  }

  var x: CGFloat {
    let raw = CGFloat(start) * pitch + translation
    let edge = min(CGFloat(count - 1) * pitch, max(0, raw))
    let excess = raw - edge
    return edge + excess / (5 + abs(excess) / 10)
  }
}
