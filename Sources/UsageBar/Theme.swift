// Colors, motion curves and type. The neutrals, panel tint, well and sheen values and the motion
// curves are taken from Cindy's menu-bar panel (makecindy/cindy, Apache-2.0,
// apps/desktop/native/menubar/macos-menubar-helper.swift). Liquid colors live in ColorStyle.swift.
import AppKit
import CoreText
import SwiftUI

enum Palette {
  static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
  }

  static func dynamicNS(_ light: NSColor, _ dark: NSColor) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
  }

  static func dynamic(_ light: NSColor, _ dark: NSColor) -> Color { Color(nsColor: dynamicNS(light, dark)) }

  // Every neutral is a warm black (Light) or warm white (Dark) at an opacity, never a fixed
  // gray, so contrast holds over whatever shows through the translucent panel.
  private static let warmBlack: UInt32 = 0x26221C
  private static let warmWhite: UInt32 = 0xF2EFE9
  private static func neutral(_ light: CGFloat, _ dark: CGFloat) -> Color { dynamic(hex(warmBlack, light), hex(warmWhite, dark)) }

  static let ink = neutral(0.92, 0.94)
  static let ink2 = neutral(0.60, 0.62)
  static let ink3 = neutral(0.42, 0.42)
  static let ink4 = neutral(0.14, 0.13)
  static let ink5 = neutral(0.05, 0.05)
  static let line = neutral(0.08, 0.07)
  static let tile = dynamic(NSColor(white: 1, alpha: 0.45), hex(warmWhite, 0.05))
  static let edge = dynamic(NSColor(white: 1, alpha: 0.8), hex(warmWhite, 0.09))
  /// Opaque: the calendar over the receipt, and text on an `ink` fill.
  static let card = dynamic(hex(0xFFFDFA), hex(0x2A2522))
  static let panelTint = dynamic(hex(0xF8F7F3, 0.5), hex(0x1A1918, 0.54))
  static let panelGlow2 = dynamic(NSColor(white: 1, alpha: 0.55), hex(0xFFF4E4, 0.04))
  static let wellTop = dynamic(NSColor(white: 1, alpha: 0.7), hex(warmWhite, 0.07))
  static let wellBottom = dynamic(NSColor(white: 1, alpha: 0.5), hex(warmWhite, 0.025))
  static let wellShade = dynamic(NSColor(white: 0, alpha: 0.06), NSColor(white: 0, alpha: 0.34))
  static let sheen = dynamic(NSColor(white: 1, alpha: 0.45), hex(warmWhite, 0.11))

  static let warn = Color(nsColor: hex(0xF3A115))
  static let warnDeep = Color(nsColor: hex(0xD9840A))
  static let error = Color(nsColor: hex(0xEF4444))
  static let errorDeep = Color(nsColor: hex(0xC93434))

  static func level(_ level: Level) -> Color? {
    switch level {
    case .ok: return nil
    case .warn: return warn
    case .error: return error
    }
  }

  /// `good` is the scheme's accent for the service.
  static func pace(_ tone: Pace.Tone, good: Color) -> Color {
    switch tone {
    case .good: return good
    case .neutral: return ink2
    case .warn: return warn
    case .error: return error
    }
  }
}

enum Motion {
  /// Cindy's open/fill curve.
  static let fill = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.5)
  /// Liquid rises slower, like a liquid settling.
  static let liquid = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.9)
  static let quick = Animation.easeOut(duration: 0.2)
  /// Switching the selected service or the page. The panel window resizes on the same curve and
  /// duration (StatusController), so content and window edge move together.
  static let swapDuration: Double = 0.35
  static let swap = Animation.timingCurve(0.22, 1, 0.36, 1, duration: swapDuration)
  static let hover = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.3)
}

enum Typeface {
  static let numberName = "BarlowCondensed-SemiBold"

  /// Barlow Condensed SemiBold for numbers (SIL OFL, bundled), as on Cindy's panel.
  static func number(_ size: CGFloat) -> Font { .custom(numberName, size: size) }

  static func registerFonts() {
    guard let url = AppResources.url("BarlowCondensed-SemiBold", "ttf", in: "Fonts") else { return }
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
  }
}

/// Finds bundled resources both in the assembled .app and under `swift run`, without relying on
/// SwiftPM's `Bundle.module` (whose lookup does not cover Contents/Resources of an app bundle).
enum AppResources {
  static func url(_ name: String, _ ext: String, in folder: String) -> URL? {
    let bundleName = "UsageBar_UsageBar.bundle"
    var roots: [URL] = []
    if let resources = Bundle.main.resourceURL {
      roots.append(resources.appendingPathComponent(bundleName))
      roots.append(resources)
    }
    roots.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))
    if let exe = Bundle.main.executableURL?.deletingLastPathComponent() { roots.append(exe.appendingPathComponent(bundleName)) }
    for root in roots {
      let candidate = root.appendingPathComponent(folder).appendingPathComponent("\(name).\(ext)")
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  private static var iconCache: [String: NSImage] = [:]

  static func icon(_ provider: String) -> NSImage? {
    if let cached = iconCache[provider] { return cached }
    guard let url = url(provider, "svg", in: "Icons"), let image = NSImage(contentsOf: url) else { return nil }
    image.isTemplate = true
    iconCache[provider] = image
    return image
  }
}
