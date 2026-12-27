// The bill page's calendar: a month at a time, the last 30 days open to pick. It opens inside the
// panel, over the receipt, not as a popover: a click in another window closes the panel.
import SwiftUI

/// A month laid out in weeks that start on Monday.
struct BillMonth: Equatable {
  let first: Date

  init(containing date: Date) {
    let calendar = Calendar.current
    first = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
  }

  func date(_ day: Int) -> Date { Calendar.current.date(byAdding: .day, value: day - 1, to: first) ?? first }

  func moved(by months: Int) -> BillMonth {
    BillMonth(containing: Calendar.current.date(byAdding: .month, value: months, to: first) ?? first)
  }

  /// Rows of seven, Monday first; nil outside the month.
  var weeks: [[Date?]] {
    let calendar = Calendar.current
    let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
    var cells: [Date?] = Array(repeating: nil, count: (calendar.component(.weekday, from: first) + 5) % 7)
    cells += (1...count).map { date($0) }
    while cells.count % 7 != 0 { cells.append(nil) }
    return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
  }

  var title: String {
    let c = Calendar.current.dateComponents([.year, .month], from: first)
    return "\(c.year ?? 0)年\(c.month ?? 0)月"
  }
}

struct BillCalendar: View {
  /// The days that can be picked, oldest first.
  let days: [Bill.Day]
  let scope: BillScope
  let onPick: (BillScope) -> Void
  @State private var month: BillMonth

  static let width: CGFloat = 264
  /// The tallest it gets, for a month of six weeks: a short receipt leaves this much room.
  static let maxHeight: CGFloat = 314

  init(days: [Bill.Day], scope: BillScope, onPick: @escaping (BillScope) -> Void) {
    self.days = days
    self.scope = scope
    self.onPick = onPick
    let shown: Date = if case .day(let date) = scope { date } else { Date() }
    _month = State(initialValue: BillMonth(containing: shown))
  }

  var body: some View {
    let byDate = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
    VStack(spacing: 2) {
      HStack(spacing: 0) {
        Text(month.title).font(.system(size: 13, weight: .semibold)).monospacedDigit()
        Spacer(minLength: 0)
        arrow("chevron.left", "上个月", by: -1, enabled: days.first.map { $0.date < month.first } ?? false)
        arrow("chevron.right", "下个月", by: 1, enabled: days.last.map { $0.date >= month.moved(by: 1).first } ?? false)
      }
      .padding(.leading, 8)
      HStack(spacing: 0) {
        ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
          Text(name).font(.system(size: 10.5)).foregroundStyle(Palette.ink3).frame(maxWidth: .infinity)
        }
      }
      .padding(.bottom, 2)
      ForEach(Array(month.weeks.enumerated()), id: \.offset) { _, week in
        HStack(spacing: 0) {
          ForEach(Array(week.enumerated()), id: \.offset) { _, date in
            Group {
              if let date {
                DayCell(date: date, day: byDate[date], today: date == days.last?.date, selected: selected == date) {
                  onPick(.on(date))
                }
              } else {
                Color.clear.frame(height: DayCell.size)
              }
            }
            .frame(maxWidth: .infinity)
          }
        }
      }
      Rectangle().fill(Palette.line).frame(height: 1).padding(.top, 5)
      HStack(spacing: 6) {
        Circle().fill(DayCell.dot).frame(width: 4, height: 4)
        Text("有用量 · 可看近 \(BillBook.length) 天").font(.system(size: 11)).foregroundStyle(Palette.ink3)
        Spacer(minLength: 0)
      }
      .padding(.leading, 8)
      .padding(.top, 5)
    }
    .padding(.horizontal, 12)
    .padding(.top, 8)
    .padding(.bottom, 10)
    .frame(width: Self.width)
    .background {
      RoundedRectangle(cornerRadius: 14).fill(Palette.card).shadow(color: .black.opacity(0.38), radius: 17, y: 12)
    }
    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.edge, lineWidth: 0.5))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("选日期")
  }

  /// The day on the receipt; none while it shows a summary.
  private var selected: Date? {
    switch scope {
    case .today: return days.last?.date
    case .day(let date): return date
    case .range: return nil
    }
  }

  private func arrow(_ symbol: String, _ help: String, by months: Int, enabled: Bool) -> some View {
    IconButton(systemName: symbol, help: help) { month = month.moved(by: months) }
      .scaleEffect(0.87)
      .disabled(!enabled)
      .opacity(enabled ? 1 : 0.3)
  }
}

private struct DayCell: View {
  static let size: CGFloat = 32
  static let dot = Palette.dynamic(Palette.hex(0x0F9888), Palette.hex(0x35D5C1))

  let date: Date
  /// Nil: outside the days that can be picked.
  let day: Bill.Day?
  let today: Bool
  let selected: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text("\(Calendar.current.component(.day, from: date))")
        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
        .monospacedDigit()
        .foregroundStyle(selected ? Palette.card : day == nil ? Palette.ink4 : day?.used == true ? Palette.ink : Palette.ink2)
        .frame(width: Self.size, height: Self.size)
        .background {
          Circle().fill(selected ? Palette.ink : hovered && day != nil ? Palette.ink5 : .clear)
          if today && !selected { Circle().strokeBorder(Palette.ink3, lineWidth: 1) }
        }
        .overlay(alignment: .bottom) {
          if day?.used == true { Circle().fill(Self.dot).frame(width: 3.5, height: 3.5).padding(.bottom, 3) }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(day == nil)
    .onHover { hovered = $0 }
    .help(label)
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var label: String {
    let c = Calendar.current.dateComponents([.month, .day, .weekday], from: date)
    let name = "\(c.month ?? 0)月\(c.day ?? 0)日 周\(Format.weekdays[((c.weekday ?? 1) - 1) % 7])\(today ? "（今天）" : "")"
    guard let day else { return name }
    return "\(name) · \(day.used ? Format.money(day.total, code: "USD") : "没有用量")"
  }
}
