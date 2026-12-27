import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let store = UsageStore()
  private var controller: StatusController?

  func applicationDidFinishLaunching(_ notification: Notification) {
    Typeface.registerFonts()
    controller = StatusController(store: store)
    store.start()
    // `--open` shows the panel right away (handy for checking the look); `--open-delay 12`
    // waits that many seconds first, so the data has loaded by the time it opens.
    let args = CommandLine.arguments
    if args.contains("--open") {
      let delay = args.firstIndex(of: "--open-delay").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 0.5
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.controller?.open() }
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    store.shutdown()
  }
}

/// `--print-bill [today|yesterday|7|30|2026-12-16]`: prints that bill (today's by default) and
/// Antigravity's 30-day cost, then exits. For checking the numbers without the UI.
if let flag = CommandLine.arguments.firstIndex(of: "--print-bill") {
  let scope = CommandLine.arguments.dropFirst(flag + 1).first.flatMap { BillScope(argument: $0) } ?? .today
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    let started = Date()
    let monthStart = BillBook.day(1 - BillBook.length, from: Date())
    let table = await PriceBook.shared.current(maxAge: 0)
    let calls = await AntigravityLedger.shared.calls(since: monthStart)
    let scanned = Date().timeIntervalSince(started)
    let report: Data? = if let cli = CodexBarApp.cliPath() { await CodexBarCLI.costReport(cli: cli, refresh: true) } else { nil }
    let checkedAt = await PriceBook.shared.checkedAt
    let counting = Date()
    let bill = BillBook(report: report, antigravity: calls, prices: table, pricesCheckedAt: checkedAt).bill(for: scope)
    print(String(format: "%@ (counted in %.0f ms)", scope.title(), Date().timeIntervalSince(counting) * 1000))
    print("prices: \(table?.count ?? 0) models, checked \(await PriceBook.shared.checkedAt.map { "\($0)" } ?? "never")")
    print(String(format: "antigravity scan: %d calls in %.1f s", calls.count, scanned))
    for service in bill.services {
      print(String(format: "%@  $%.2f", service.name, service.subtotal))
      for line in service.lines {
        print(String(format: "  %-26@ %12.0f tok  %@", line.name as NSString, line.tokens,
                     line.cost.map { String(format: "$%.2f", $0) } ?? "未计价"))
      }
    }
    for day in bill.days { print(String(format: "  %@  $%.2f%@", BillBook.keyFormatter.string(from: day.date), day.total, day.used ? "" : "  没有用量")) }
    print(String(format: "TOTAL $%.2f · %d models", bill.total, bill.modelCount))
    if bill.isSummary { print(String(format: "average $%.2f over %d days with use", bill.averageDay, bill.usedDays)) }
    if let report {
      for (id, cost) in CodexBarParsing.tokenCosts(fromCLI: report) { print(String(format: "cost card: %@ 30 days $%.2f", id, cost.monthCost ?? 0)) }
    }
    if let cost = AgyCall.cost(calls, prices: table) {
      print(String(format: "antigravity today $%.2f · 30 days $%.2f (%.0f tokens)", cost.todayCost ?? 0, cost.monthCost ?? 0, cost.monthTokens))
    }
    done.signal()
  }
  done.wait()
  exit(0)
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
