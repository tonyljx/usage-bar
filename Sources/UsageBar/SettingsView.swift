// The settings page, shown in place of the usage view when 设置 is clicked. Cards and choices are
// Liquid Glass on macOS 26 (`glassEffect`), and the popover material before that.
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @ObservedObject var store: UsageStore
  @Binding var style: ColorStyle
  @Binding var material: PanelMaterial
  let onBack: () -> Void
  let onQuit: () -> Void
  @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
  /// 今日账单's printer sound; on unless turned off here.
  @AppStorage(ReceiptSound.settingKey) private var billSound = true
  /// Price Gemini 4 Neon S as Neon until it has a public price; on unless turned off here.
  @AppStorage(PriceTable.neonSKey) private var neonSAsNeon = true

  /// Preview services for the 品牌色 card: the ones on screen, else the usual four.
  private var previewIDs: [String] {
    let ids = store.measured.prefix(4).map(\.id)
    return ids.isEmpty ? ["claude", "codex", "grok", "antigravity"] : ids
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 4) {
        IconButton(systemName: "chevron.left", help: "返回", action: onBack)
        Text("设置").font(.system(size: 20, weight: .bold)).tracking(-0.4)
        Spacer(minLength: 0)
      }
      .padding(.leading, 10)
      .padding(.trailing, 12)
      .padding(.top, 12)

      SectionTitle("配色")
      VStack(spacing: 8) {
        StyleOption(option: .brand, selected: style == .brand, ids: previewIDs, wide: true) { pick(.brand) }
        HStack(spacing: 8) {
          ForEach(ColorStyle.allCases.filter { !$0.isBrand }) { option in
            StyleOption(option: option, selected: style == option, ids: previewIDs, wide: false) { pick(option) }
          }
        }
      }
      .padding(.horizontal, 14)

      SectionTitle("面板材质")
      HStack(spacing: 8) {
        ForEach(PanelMaterial.allCases) { option in
          MaterialOption(option: option, selected: effectiveMaterial == option) {
            withAnimation(Motion.swap) { material = option }
          }
        }
      }
      .padding(.horizontal, 14)

      if !store.measured.isEmpty {
        SectionTitle("订阅套餐")
        VStack(spacing: 0) {
          ForEach(Array(store.measured.enumerated()), id: \.element.id) { index, provider in
            if index > 0 { Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, 14) }
            PlanRow(provider: provider, typed: store.planOverrides[provider.id] ?? "") { text in
              store.setPlanOverride(text, for: provider.id)
            }
          }
        }
        .glassCard(cornerRadius: 14)
        .padding(.horizontal, 14)
        Text("留空时显示自动识别的套餐，填写后优先显示你填的名称")
          .font(.system(size: 11))
          .foregroundStyle(Palette.ink3)
          .padding(.leading, 22)
          .padding(.top, 6)
      }

      SectionTitle("账单计价")
      SettingRow(title: "Neon S 按 Neon 计价") {
        Toggle("", isOn: $neonSAsNeon)
          .toggleStyle(.switch)
          .controlSize(.small)
          .labelsHidden()
      }
      .glassCard(cornerRadius: 14)
      .padding(.horizontal, 14)
      .onChange(of: neonSAsNeon) { store.repriceCosts() }
      Text("Gemini 4 Neon S 还没有公开价，暂按 Neon 的价格估算，查到公开价后自动改用；关掉则显示「未计价」")
        .font(.system(size: 11))
        .foregroundStyle(Palette.ink3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 22)
        .padding(.top, 6)

      SectionTitle("通用")
      VStack(spacing: 0) {
        SettingRow(title: "开机自动启动") {
          Toggle("", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, 14)
        SettingRow(title: "账单音效") {
          Toggle("", isOn: $billSound)
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        .help("打印今日账单时的出纸声和撕纸声；系统设置里关了「播放用户界面音效」时也不响")
        Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, 14)
        SettingRow(title: "刷新") { Text("每 5 分钟").foregroundStyle(Palette.ink2) }
        Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, 14)
        SettingRow(title: "数据来源") { Text(store.mode.label).foregroundStyle(Palette.ink2).lineLimit(1) }
      }
      .glassCard(cornerRadius: 14)
      .padding(.horizontal, 14)

      HStack {
        Text("UsageBar \(Self.version)").font(.system(size: 11.5)).foregroundStyle(Palette.ink3)
        Spacer(minLength: 8)
        GlassButton(title: "退出 UsageBar", action: onQuit)
      }
      .padding(.leading, 20)
      .padding(.trailing, 14)
      .padding(.top, 16)
      .padding(.bottom, 14)
    }
  }

  private var effectiveMaterial: PanelMaterial {
    material == .liquid && !PanelMaterial.liquidAvailable ? .system : material
  }

  private func pick(_ option: ColorStyle) {
    withAnimation(Motion.swap) { style = option }
  }

  private func setLaunchAtLogin(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      NSLog("UsageBar: launch at login failed: \(error.localizedDescription)")
    }
    launchAtLogin = SMAppService.mainApp.status == .enabled
  }

  private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
}

private struct SectionTitle: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(Palette.ink3)
      .padding(.leading, 22)
      .padding(.top, 16)
      .padding(.bottom, 8)
  }
}

private struct SettingRow<Trailing: View>: View {
  let title: String
  @ViewBuilder let trailing: Trailing

  var body: some View {
    HStack(spacing: 10) {
      Text(title).font(.system(size: 13))
      Spacer(minLength: 8)
      trailing.font(.system(size: 12.5))
    }
    .padding(.horizontal, 14)
    .frame(height: 40)
  }
}

/// A service and its plan. The field shows what the user typed; the reported plan is the placeholder.
private struct PlanRow: View {
  let provider: Provider
  let typed: String
  let onChange: (String) -> Void
  @State private var text = ""

  var body: some View {
    HStack(spacing: 8) {
      ProviderLogo(id: provider.id, size: 14).foregroundStyle(Palette.ink2)
      Text(provider.name).font(.system(size: 13))
      Spacer(minLength: 8)
      TextField(provider.plan ?? "未知", text: $text)
        .textFieldStyle(.plain)
        .multilineTextAlignment(.trailing)
        .font(.system(size: 12.5))
        .frame(maxWidth: 140)
        .onChange(of: text) { _, value in onChange(value) }
    }
    .padding(.horizontal, 14)
    .frame(height: 40)
    .onAppear { text = typed }
  }
}

/// One color choice: mini tubes in its colors and its name; the chosen one is tinted and ringed.
private struct StyleOption: View {
  let option: ColorStyle
  let selected: Bool
  let ids: [String]
  let wide: Bool
  let action: () -> Void
  @State private var hovered = false

  private static let samples: [Double] = [0.82, 0.6, 0.9, 0.46]

  var body: some View {
    let accent = option.isBrand ? Palette.ink2 : option.tint(for: "").accent
    Button(action: action) {
      Group {
        if wide {
          HStack(spacing: 14) {
            tubes(width: 11, height: 38)
            VStack(alignment: .leading, spacing: 2) {
              Text("品牌色").font(.system(size: 13, weight: .semibold))
              Text("每个服务用自己的颜色").font(.system(size: 11.5)).foregroundStyle(Palette.ink3)
            }
            Spacer(minLength: 0)
            check
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 12)
        } else {
          VStack(spacing: 7) {
            tubes(width: 7, height: 30)
            Text(option.title).font(.system(size: 11.5, weight: selected ? .semibold : .regular)).lineLimit(1)
              .foregroundStyle(selected ? Palette.ink : Palette.ink2)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 11)
        }
      }
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .glassCard(cornerRadius: 12, tint: selected ? accent.opacity(0.18) : nil, interactive: true)
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(selected ? accent : .clear, lineWidth: 1.5))
      .scaleEffect(hovered && !selected ? 1.015 : 1)
    }
    .buttonStyle(PressScaleStyle())
    .onHover { inside in withAnimation(Motion.hover) { hovered = inside } }
    .help(option.isBrand ? "品牌色：每个服务用自己的颜色" : "主题色：\(option.title)")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private var check: some View {
    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
      .font(.system(size: 16))
      .foregroundStyle(selected ? Palette.ink : Palette.ink4)
  }

  private func tubes(width: CGFloat, height: CGFloat) -> some View {
    HStack(spacing: width * 0.45) {
      ForEach(Array(Self.samples.enumerated()), id: \.offset) { index, fill in
        let id = ids.indices.contains(index) ? ids[index] : ""
        let shape = RoundedRectangle(cornerRadius: width / 2, style: .circular)
        ZStack(alignment: .bottom) {
          shape.fill(Palette.ink5)
          shape.fill(LinearGradient(colors: option.liquid(id, .ok), startPoint: .top, endPoint: .bottom))
            .frame(height: height * fill)
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.ink4, lineWidth: 0.5))
      }
    }
  }
}

/// A material choice, with a small swatch of how it looks.
private struct MaterialOption: View {
  let option: PanelMaterial
  let selected: Bool
  let action: () -> Void
  private var enabled: Bool { option == .system || PanelMaterial.liquidAvailable }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        swatch
        VStack(alignment: .leading, spacing: 1) {
          Text(option.title).font(.system(size: 12.5, weight: .semibold))
          Text(option.subtitle).font(.system(size: 10.5)).foregroundStyle(Palette.ink3).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 10)
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .glassCard(cornerRadius: 12, tint: selected ? Palette.ink.opacity(0.08) : nil, interactive: enabled)
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Palette.ink2 : .clear, lineWidth: 1.5))
    }
    .buttonStyle(PressScaleStyle())
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.5)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private var swatch: some View {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    if option == .liquid {
      ZStack {
        shape.fill(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
        shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
      }
      .frame(width: 26, height: 26)
      .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
    } else {
      shape.fill(.regularMaterial)
        .overlay(shape.fill(Palette.panelTint))
        .overlay(shape.strokeBorder(Palette.ink4, lineWidth: 0.5))
        .frame(width: 26, height: 26)
    }
  }
}

private struct GlassButton: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Palette.ink2)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassCard(cornerRadius: 99, interactive: true)
    }
    .buttonStyle(PressScaleStyle())
  }
}

extension View {
  /// Liquid Glass on macOS 26; the translucent material with a hairline edge before that.
  @ViewBuilder
  func glassCard(cornerRadius: CGFloat, tint: Color? = nil, interactive: Bool = false) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    if #available(macOS 26, *) {
      self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
    } else {
      self
        .background(shape.fill(.ultraThinMaterial))
        .background(shape.fill(tint ?? .clear))
        .overlay(shape.strokeBorder(Palette.edge, lineWidth: 0.5))
    }
  }
}
