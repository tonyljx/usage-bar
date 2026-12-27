// The two color schemes, chosen in 设置 › 配色 (the design drafts are design/scheme-1.png and
// design/scheme-2.png):
//   • 品牌色: each service's tube takes its brand color. A low tube keeps its color and gets an
//     amber rim instead (Claude's terra cotta is too close to the amber warning); a critical one
//     turns red, which no brand uses.
//   • 主题色: every tube takes one theme color, one of four palettes; low turns amber, critical red.
import SwiftUI

enum ColorStyle: String, CaseIterable, Identifiable {
  case brand, mint, mist, lavender, cindy

  static let defaultsKey = "colorStyle"
  static let standard: ColorStyle = .brand

  var id: String { rawValue }
  var isBrand: Bool { self == .brand }

  var title: String {
    switch self {
    case .brand: return "品牌色 · 每个服务一个颜色"
    case .mint: return "薄荷青"
    case .mist: return "雾蓝"
    case .lavender: return "薰衣草"
    case .cindy: return "Cindy 原色"
    }
  }

  /// The liquid gradient (top, bottom) and the accent used for the selected rim, the "稳" chip,
  /// and in 品牌色 the service's logo.
  struct Tint {
    let top: Color
    let bottom: Color
    let accent: Color
  }

  func tint(for provider: String) -> Tint {
    switch self {
    case .brand: return Self.brandTint(provider)
    case .mint: return Self.tint(dark: (0x35D5C1, 0x23B3A6, 0x35D5C1), light: (0x1FBFAA, 0x109A8B, 0x109A8B))
    case .mist: return Self.tint(dark: (0x8CB6FF, 0x5B8FF0, 0x8CB6FF), light: (0x5B97F8, 0x2F6FDB, 0x2F6FDB))
    case .lavender: return Self.tint(dark: (0xB9A3FF, 0x8C6FF0, 0xB9A3FF), light: (0x9A7EF5, 0x6A4AD6, 0x6A4AD6))
    case .cindy: return Self.cindyTint
    }
  }

  /// The liquid for a service at a level.
  func liquid(_ provider: String, _ level: Level) -> [Color] {
    switch level {
    case .error: return [Palette.error, Palette.errorDeep]
    case .warn where !isBrand: return [Palette.warn, Palette.warnDeep]
    default:
      let tint = tint(for: provider)
      return [tint.top, tint.bottom]
    }
  }

  /// The glow in the panel's top-left corner.
  var glow: Color {
    switch self {
    case .brand, .cindy: return Palette.dynamic(Palette.hex(0xEA6B17, 0.09), Palette.hex(0xEA6B17, 0.12))
    case .mint: return Palette.dynamic(Palette.hex(0x1FBFAA, 0.16), Palette.hex(0x35D5C1, 0.12))
    case .mist: return Palette.dynamic(Palette.hex(0x5B97F8, 0.16), Palette.hex(0x6EA0FF, 0.15))
    case .lavender: return Palette.dynamic(Palette.hex(0x9A7EF5, 0.18), Palette.hex(0xA082FF, 0.16))
    }
  }

  // MARK: Values

  private typealias Triple = (top: UInt32, bottom: UInt32, accent: UInt32)

  private static func tint(dark: Triple, light: Triple) -> Tint {
    Tint(top: Palette.dynamic(Palette.hex(light.top), Palette.hex(dark.top)),
         bottom: Palette.dynamic(Palette.hex(light.bottom), Palette.hex(dark.bottom)),
         accent: Palette.dynamic(Palette.hex(light.accent), Palette.hex(dark.accent)))
  }

  /// Cindy's own liquid: warm white (Dark) or warm black (Light) at an opacity.
  private static let cindyTint = Tint(
    top: Palette.dynamic(Palette.hex(0x26221C, 0.58), Palette.hex(0xF2EFE9, 0.82)),
    bottom: Palette.dynamic(Palette.hex(0x26221C, 0.42), Palette.hex(0xF2EFE9, 0.58)),
    accent: Palette.dynamic(Palette.hex(0x26221C, 0.8), Palette.hex(0xF2EFE9, 0.9)))

  /// Brand colors, tuned to a similar lightness so no tube shouts. OpenAI and xAI are black and
  /// white only: Codex takes Cindy's periwinkle, Grok silver (Dark) or graphite (Light).
  private static func brandTint(_ provider: String) -> Tint {
    switch provider {
    case "claude": return tint(dark: (0xEB9474, 0xD97757, 0xE08664), light: (0xE0845F, 0xC4623F, 0xC4623F))
    case "codex": return tint(dark: (0xA3BAFF, 0x7A9DFF, 0x8FACFF), light: (0x7F9FFB, 0x5577E6, 0x5577E6))
    case "grok": return tint(dark: (0xEFEBE5, 0xB9B2A8, 0xD6D0C7), light: (0x8A847C, 0x5C5750, 0x5C5750))
    case "antigravity": return tint(dark: (0x86D9A3, 0x55B67A, 0x6CC88E), light: (0x4FB878, 0x2F925A, 0x2F925A))
    case "gemini": return tint(dark: (0xC7ADF7, 0xAB87EA, 0xB99AF0), light: (0xA283EA, 0x7C58CF, 0x7C58CF))
    case "cursor": return tint(dark: (0xF7A57A, 0xE9773F, 0xF08E5C), light: (0xEC8752, 0xCF5F25, 0xCF5F25))
    default: return cindyTint
    }
  }
}

private struct ColorStyleKey: EnvironmentKey {
  static let defaultValue = ColorStyle.standard
}

extension EnvironmentValues {
  var colorStyle: ColorStyle {
    get { self[ColorStyleKey.self] }
    set { self[ColorStyleKey.self] = newValue }
  }
}
