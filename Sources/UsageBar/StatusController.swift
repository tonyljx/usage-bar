import AppKit
import Combine
import SwiftUI

final class MenubarPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

/// The menu-bar item (the selected service's logo and what it has left) and the panel it opens.
/// Panel behavior follows Cindy's StatusController: anchored under the item, fades in 6pt from
/// above, closes on a click elsewhere or Esc.
@MainActor
final class StatusController: NSObject {
  private let store: UsageStore
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var panel: MenubarPanel?
  private var outsideMonitor: Any?
  private var keyMonitor: Any?
  private var closedByStatusPressAt: TimeInterval?
  private var cancellables: Set<AnyCancellable> = []
  private var hosting: NSView?
  private var appliedMaterial: PanelMaterial?
  private(set) var isOpen = false

  private static let screenGap: CGFloat = 6
  private static let sideMargin: CGFloat = 8

  init(store: UsageStore) {
    self.store = store
    super.init()
    statusItem.autosaveName = "usagebar.status"
    if let button = statusItem.button {
      button.target = self
      button.action = #selector(toggle)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.imagePosition = .imageLeading
      button.setAccessibilityLabel("AI 用量")
    }
    store.$providers.sink { [weak self] _ in DispatchQueue.main.async { self?.updateStatusItem() } }.store(in: &cancellables)
    store.$selected.sink { [weak self] _ in DispatchQueue.main.async { self?.updateStatusItem() } }.store(in: &cancellables)
    UserDefaults.standard.publisher(for: \.panelMaterial).removeDuplicates()
      .sink { [weak self] _ in DispatchQueue.main.async { self?.applyMaterial() } }.store(in: &cancellables)
    store.$contentHeight.removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.layoutPanel(animated: true) } }
      .store(in: &cancellables)
    updateStatusItem()
  }

  // MARK: Status item

  /// The selected service's logo and what it has left; amber or red when it is running low.
  private func updateStatusItem() {
    guard let button = statusItem.button else { return }
    let shown = store.selectedProvider ?? store.tightest
    button.image = Self.statusLogo(shown?.id)
    let window = shown?.binding
    let text = window.map { " \(Format.percent($0.remaining))%" } ?? " —"
    let font = NSFont(name: Typeface.numberName, size: 14) ?? .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    var attributes: [NSAttributedString.Key: Any] = [.font: font, .baselineOffset: -0.5]
    switch shown?.level {
    case .warn: attributes[.foregroundColor] = Palette.hex(0xF3A115)
    case .error: attributes[.foregroundColor] = Palette.hex(0xEF4444)
    default: break
    }
    button.attributedTitle = NSAttributedString(string: text, attributes: attributes)
    if let shown, let window {
      button.toolTip = "\(shown.name) · \(window.label) 剩 \(Format.percent(window.remaining))%"
      if shown.cacheWarning != nil, let at = shown.updatedAt {
        button.toolTip = (button.toolTip ?? "") + " · 缓存于 \(Format.time(at))"
      }
    } else {
      button.toolTip = store.headline.text
    }
    button.setAccessibilityLabel(button.toolTip)
  }

  /// The service's logo as a template image, so the menu bar tints it; a gauge before any data.
  private static func statusLogo(_ id: String?) -> NSImage? {
    let size = NSSize(width: 15, height: 15)
    if let id, let logo = AppResources.icon(id)?.copy() as? NSImage {
      logo.size = size
      logo.isTemplate = true
      return logo
    }
    let symbol = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "AI 用量")
    symbol?.isTemplate = true
    return symbol
  }

  // MARK: Panel

  @objc private func toggle() {
    if let closed = closedByStatusPressAt, ProcessInfo.processInfo.systemUptime - closed < 0.4 {
      closedByStatusPressAt = nil
      return
    }
    isOpen ? close() : open()
  }

  func open() {
    guard !isOpen else { return }
    isOpen = true
    let panel = ensurePanel()
    store.panelOpened()
    layoutPanel(animated: false)
    let target = panel.frame
    panel.setFrame(target.offsetBy(dx: 0, dy: 6), display: false)
    panel.alphaValue = 0
    panel.makeKeyAndOrderFront(nil)
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.22
      context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
      panel.animator().alphaValue = 1
      panel.animator().setFrame(target, display: true)
    }
    statusItem.button?.highlight(true)
    installMonitors()
  }

  func close() {
    guard isOpen, let panel else { return }
    isOpen = false
    store.panelClosed()
    removeMonitors()
    statusItem.button?.highlight(false)
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = 0.16
      context.timingFunction = CAMediaTimingFunction(name: .easeIn)
      panel.animator().alphaValue = 0
    }, completionHandler: { [weak self] in
      Task { @MainActor in
        guard let self, !self.isOpen else { return }
        panel.orderOut(nil)
      }
    })
  }

  private func ensurePanel() -> MenubarPanel {
    if let panel { return panel }
    let panel = MenubarPanel(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 560),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

    let content = NSHostingView(rootView: PanelView(store: store, onOpenCodexBar: { [weak self] in self?.openCodexBar() },
                                                    onQuit: { NSApp.terminate(nil) }))
    // The window's size is ours alone (layoutPanel). By default the hosting view pins the window
    // to the content's height, so a taller or shorter page resized it at once around its bottom
    // edge (the top jumped) before our animation moved it back.
    content.sizingOptions = []
    hosting = content
    self.panel = panel
    applyMaterial()
    return panel
  }

  /// Puts the SwiftUI content on the chosen material: the popover's frosted glass, or (macOS 26)
  /// a Liquid Glass view. Runs again when the setting changes, even while the panel is open.
  private func applyMaterial() {
    let material = PanelMaterial.current
    guard let panel, let hosting, material != appliedMaterial else { return }
    appliedMaterial = material
    hosting.removeFromSuperview()
    hosting.autoresizingMask = [.width, .height]
    if material == .liquid, #available(macOS 26, *) {
      let glass = NSGlassEffectView()
      glass.style = .regular
      glass.cornerRadius = PanelView.radius
      glass.contentView = hosting
      panel.contentView = glass
    } else {
      let frosted = NSVisualEffectView()
      frosted.material = .popover
      frosted.blendingMode = .behindWindow
      frosted.state = .active
      frosted.maskImage = Self.mask(radius: PanelView.radius)
      hosting.frame = frosted.bounds
      frosted.addSubview(hosting)
      panel.contentView = frosted
    }
    panel.invalidateShadow()
  }

  private static func mask(radius: CGFloat) -> NSImage {
    let edge = radius * 2 + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }

  /// Right edge under the status item (kept on screen), top just below the menu bar.
  private func layoutPanel(animated: Bool) {
    guard let panel, isOpen else { return }
    let height = store.contentHeight > 0 ? store.contentHeight : 560
    let button = statusItem.button
    // A menu-bar manager (Ice, Bartender) may park a hidden item far off screen; the anchor then
    // counts only when it is on a screen, else the panel opens at the main screen's top right.
    let placed = button?.window.map { $0.convertToScreen(button!.convert(button!.bounds, to: nil)) }
    let anchorScreen = placed.flatMap { rect in NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } }
    let anchor = anchorScreen == nil ? nil : placed
    let screen = anchorScreen ?? NSScreen.main ?? NSScreen.screens[0]
    let visible = screen.visibleFrame
    let top = min(anchor?.minY ?? visible.maxY, visible.maxY) - Self.screenGap
    let width = PanelView.width
    let center = anchor?.midX ?? (visible.maxX - width / 2 - Self.sideMargin)
    let right = min(visible.maxX - Self.sideMargin, center + width / 2)
    let x = max(visible.minX + Self.sideMargin, right - width)
    let frame = NSRect(x: x, y: top - height, width: width, height: height)
    if panel.frame.equalTo(frame) { return }
    if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = Motion.swapDuration
        context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        context.allowsImplicitAnimation = true
        panel.animator().setFrame(frame, display: true)
      }
    } else {
      panel.setFrame(frame, display: true)
    }
  }

  private func installMonitors() {
    removeMonitors()
    outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.isOpen else { return }
        // A press on our own item arrives here too; close now and let `toggle` skip that click.
        if let button = self.statusItem.button, let window = button.window,
           window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation) {
          self.closedByStatusPressAt = ProcessInfo.processInfo.systemUptime
        }
        self.close()
      }
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      guard let self, self.isOpen else { return event }
      if event.keyCode == 53 { // Esc: the calendar first, then the panel
        if self.store.billCalendarOpen { self.store.billCalendarOpen = false } else { self.close() }
        return nil
      }
      if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "r" {
        self.store.refresh(force: true)
        return nil
      }
      if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "y" {
        self.store.toggleYesterday()
        return nil
      }
      // There is no Edit menu in a menu-bar app, so send the text-editing shortcuts ourselves.
      if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
         let action = Self.editActions[event.charactersIgnoringModifiers ?? ""],
         NSApp.sendAction(action, to: nil, from: self) {
        return nil
      }
      return event
    }
  }

  private static let editActions: [String: Selector] = [
    "x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)),
    "a": #selector(NSText.selectAll(_:)), "z": Selector(("undo:")),
  ]

  private func removeMonitors() {
    if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    outsideMonitor = nil
    keyMonitor = nil
  }

  private func openCodexBar() {
    close()
    guard let url = CodexBarApp.appURL else { return }
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
  }
}
