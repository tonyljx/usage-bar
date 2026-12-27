// The panel's material, chosen in 设置 › 面板材质: the popover's frosted glass (NSVisualEffectView),
// or Liquid Glass on macOS 26 (NSGlassEffectView for the window, `glassEffect` for the cards on it).
import AppKit
import SwiftUI

enum PanelMaterial: String, CaseIterable, Identifiable {
  case system, liquid

  static let defaultsKey = "panelMaterial"
  static let standard: PanelMaterial = .system

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: return "系统毛玻璃"
    case .liquid: return "Liquid Glass"
    }
  }

  var subtitle: String {
    switch self {
    case .system: return "和系统弹出菜单一样"
    case .liquid: return Self.liquidAvailable ? "液态玻璃" : "需要 macOS 26"
    }
  }

  static var liquidAvailable: Bool {
    if #available(macOS 26, *) { return true }
    return false
  }

  /// What is in effect: Liquid Glass falls back to the frosted glass before macOS 26.
  static var current: PanelMaterial {
    let stored = PanelMaterial(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? standard
    return stored == .liquid && !liquidAvailable ? .system : stored
  }
}

extension UserDefaults {
  /// KVO-observable, so the panel window can swap its material when the setting changes.
  @objc dynamic var panelMaterial: String? { string(forKey: PanelMaterial.defaultsKey) }
}

private struct PanelMaterialKey: EnvironmentKey {
  static let defaultValue = PanelMaterial.standard
}

extension EnvironmentValues {
  var panelMaterial: PanelMaterial {
    get { self[PanelMaterialKey.self] }
    set { self[PanelMaterialKey.self] = newValue }
  }
}

/// A card on the panel: the faint tile on the frosted glass, a glass card on Liquid Glass.
private struct PanelCard: ViewModifier {
  let radius: CGFloat
  let fill: Color
  var stroke = true
  @Environment(\.panelMaterial) private var material

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if material == .liquid {
      content.glassCard(cornerRadius: radius)
    } else {
      content
        .background(shape.fill(fill))
        .overlay(shape.strokeBorder(stroke ? Palette.line : .clear, lineWidth: 0.5))
    }
  }
}

extension View {
  func panelCard(radius: CGFloat, fill: Color = Palette.tile, stroke: Bool = true) -> some View {
    modifier(PanelCard(radius: radius, fill: fill, stroke: stroke))
  }
}
