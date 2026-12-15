import Foundation

/// 面板和聊天共用本地日界线。按实际完成时间归档，保留同名记录各自的标识。
struct ScheduleOverview {
  struct Day: Identifiable {
    let id: Date
    let items: [NudgeItem]
  }

  let pending: [NudgeItem]
  let today: [NudgeItem]
  let thoughts: [NudgeItem]
  private let earlier: [NudgeItem]
  private let calendar: Calendar
  var hasHistory: Bool { !earlier.isEmpty }

  init(_ items: [NudgeItem], now: Date = .now, calendar: Calendar = .current) {
    self.calendar = calendar
    let start = calendar.startOfDay(for: now)
    pending = items.filter(\.isActiveAction).sorted(by: NudgeItem.mirrorUrgencyComparator)
    thoughts = items.filter {
      $0.kind == .thought && $0.status == .active && calendar.isDate($0.createdAt, inSameDayAs: now)
    }
    let completed = items.filter { $0.footprintDate != nil }
    today = completed.filter { $0.isFootprint(on: now, calendar: calendar) }.sorted {
      Self.newest($0, $1)
    }
    earlier = completed.filter { ($0.completedAt ?? $0.createdAt) < start }
  }

  private static func newest(_ a: NudgeItem, _ b: NudgeItem) -> Bool {
    (a.completedAt ?? a.createdAt) > (b.completedAt ?? b.createdAt)
  }

  var history: [Day] {
    Dictionary(grouping: earlier) { calendar.startOfDay(for: $0.completedAt ?? $0.createdAt) }
      .map { Day(id: $0.key, items: $0.value.sorted { Self.newest($0, $1) }) }
      .sorted { $0.id > $1.id }
  }
}
