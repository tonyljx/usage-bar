import Foundation

enum Format {
  /// "2h", "5d", "42m": the countdown under a tube.
  static func countdownShort(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int((seconds / 60).rounded()))
    let d = minutes / 1440, h = (minutes % 1440) / 60, m = minutes % 60
    if d > 0 { return "\(d)d" }
    if h > 0 { return "\(h)h" }
    return "\(m)m"
  }

  /// "4 天 5 小时", "2 小时 6 分", "12 分钟".
  static func countdownLong(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int((seconds / 60).rounded()))
    let d = minutes / 1440, h = (minutes % 1440) / 60, m = minutes % 60
    if d > 0 { return "\(d) 天 \(h) 小时" }
    if h > 0 { return "\(h) 小时 \(m) 分" }
    return "\(m) 分钟"
  }

  /// "15:30" today, "12/10 15:27" on another day.
  static func time(_ date: Date, now: Date = Date()) -> String {
    let hm = hourMinute.string(from: date)
    if Calendar.current.isDate(date, inSameDayAs: now) { return hm }
    return "\(monthDay(date)) \(hm)"
  }

  /// By `Calendar`'s weekday, Sunday first: "周" + `weekdays[weekday - 1]`.
  static let weekdays = ["日", "一", "二", "三", "四", "五", "六"]

  static func monthDay(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.month, .day], from: date)
    return "\(c.month ?? 0)/\(c.day ?? 0)"
  }

  static func ago(_ date: Date, now: Date = Date()) -> String {
    let s = now.timeIntervalSince(date)
    if s < 45 { return "刚刚更新" }
    if s < 3600 { return "\(Int((s / 60).rounded())) 分钟前更新" }
    return "\(time(date, now: now)) 更新"
  }

  static func grouped(_ value: Double) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.maximumFractionDigits = value.rounded() == value ? 0 : 2
    return f.string(from: NSNumber(value: value)) ?? String(value)
  }

  static func money(_ value: Double, code: String?) -> String {
    guard let code, code.count == 3 else { return grouped(value) }
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = code
    f.locale = Locale(identifier: "en_US")
    f.maximumFractionDigits = value >= 1000 ? 0 : 2
    return f.string(from: NSNumber(value: value)) ?? "\(value)"
  }

  static func tokens(_ value: Double) -> String {
    switch value {
    case 1_000_000_000...: return String(format: "%.1fB", value / 1_000_000_000)
    case 1_000_000...: return String(format: "%.0fM", value / 1_000_000)
    case 1_000...: return String(format: "%.0fK", value / 1_000)
    default: return String(Int(value))
    }
  }

  /// Chinese units for the receipt: "8.4亿", "3233万", "6.1万", "980".
  static func tokensCN(_ value: Double) -> String {
    switch value {
    case 100_000_000...: return String(format: "%.1f亿", value / 100_000_000)
    case 1_000_000...: return String(format: "%.0f万", value / 10_000)
    case 10_000...: return String(format: "%.1f万", value / 10_000)
    default: return String(Int(value))
    }
  }

  static func percent(_ value: Double) -> Int { Int(value.rounded()) }

  private static let hourMinute: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
  }()
}

