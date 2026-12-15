import Foundation
import SwiftUI

/// 待办与完成记录共用一行布局。逾期仅强调时间，保留原有完成和清理入口。
struct MirrorItemRowView: View {
  let item: NudgeItem
  let now: Date
  var isCompact: Bool = false
  var onClear: (() -> Void)? = nil
  let onCorrect: () -> Void
  var onToggleComplete: (() -> Void)? = nil

  var body: some View {
    HStack(spacing: 7) {
      leadingControl.frame(width: ComposerLayout.buttonSide, height: ComposerLayout.buttonSide)

      VStack(alignment: .leading, spacing: 2) {
        Text(item.content)
          .font(isCompact ? .callout : .subheadline)
          .foregroundStyle(textStyle)
          .lineLimit(isCompact ? 2 : 3)
          .frame(maxWidth: .infinity, alignment: .leading)

        if item.isOverdue(at: now), let target = item.targetDate {
          Label("已逾期 · 原定 " + DateResolver.formatDisplayTime(target), systemImage: "clock")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
          if let reminder = item.reminderDate, reminder > now {
            Text("下次提醒 " + DateResolver.formatDisplayTime(reminder))
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        } else if item.status == .active, let target = item.targetDate,
          let reminder = item.reminderDate, reminder < target
        {
          let lead = DateResolver.leadDescription(target: target, reminder: reminder)
          let deadline = DateResolver.formatDisplayTime(target) + " 截止"
          ViewThatFits(in: .horizontal) {
            Text("\(deadline) · \(lead)提醒").fixedSize()
            VStack(alignment: .leading, spacing: 2) {
              Text(deadline)
              Text("\(lead)提醒")
            }
          }
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
      }

      if let trailingLabel {
        Text(trailingLabel)
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .fixedSize()
      }
      if let onClear {
        Menu {
          if item.kind == .completedLog && item.status == .completed {
            Button("更正为逾期待办…", systemImage: "clock.arrow.circlepath", action: onCorrect)
          }
          Button("移至回收站", systemImage: "trash", role: .destructive, action: onClear)
        } label: {
          Image(systemName: "ellipsis").foregroundStyle(.secondary)
            #if os(iOS)
              .frame(width: 44, height: 44)
            #else
              .frame(width: 24, height: 24)
            #endif
            .contentShape(Rectangle())
        }
        #if os(macOS)
          .menuStyle(.button)
        #endif
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("更多操作，\(item.content)")
      }
    }
    .padding(.vertical, isCompact ? 1 : 4)
  }

  @ViewBuilder
  private var leadingControl: some View {
    switch item.kind {
    case .scheduledAction, .openAction:
      Button {
        HapticsManager.lightTap()
        onToggleComplete?()
      } label: {
        Image(systemName: item.status == .completed ? "checkmark.circle.fill" : "circle")
          .font(.system(size: isCompact ? 14 : 16))
          .foregroundStyle(item.status == .completed ? Color.accentColor : .secondary)
          .contentTransition(.symbolEffect(.replace))
          #if os(iOS)
            .frame(width: 44, height: 44)
          #else
            .frame(width: 26, height: 26)
          #endif
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        item.status == .completed ? "恢复待办，\(item.content)" : "标记完成，\(item.content)")

    case .completedLog:
      Image(systemName: "checkmark.circle")
        .font(.system(size: isCompact ? 14 : 16))
        .foregroundStyle(.secondary)

    case .thought:
      Image(systemName: "sparkles")
        .font(.system(size: isCompact ? 12 : 13))
        .foregroundStyle(.secondary)
    }
  }

  private var textStyle: Color {
    if item.kind == .completedLog || item.kind == .thought || item.status == .completed {
      return .secondary
    }
    return .primary
  }

  private var trailingLabel: String? {
    if item.kind == .completedLog || item.status == .completed {
      let time = item.completedAt ?? item.createdAt
      return Self.timeFormatter.string(from: time)
    }

    if let targetDate = item.targetDate, !item.isOverdue(at: now) {
      if item.status == .active, let reminder = item.reminderDate, reminder < targetDate {
        return nil
      }
      return Self.formatTargetDate(targetDate)
    }

    return nil
  }

  private static func formatTargetDate(_ date: Date) -> String {
    let calendar = Calendar.current
    let timeText = timeFormatter.string(from: date)
    if calendar.isDateInToday(date) {
      return timeText
    }
    if calendar.isDateInTomorrow(date) {
      return "明天 \(timeText)"
    }
    return monthDayTimeFormatter.string(from: date)
  }

  private static let timeFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "zh_CN")
    df.dateFormat = "HH:mm"
    return df
  }()

  private static let monthDayTimeFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "zh_CN")
    df.dateFormat = "M月d日 HH:mm"
    return df
  }()
}
