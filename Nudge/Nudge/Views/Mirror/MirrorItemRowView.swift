import Foundation
import SwiftUI

/// 「今日双向时间镜」单行条目展示：支持轻点完成，严禁任何红色逾期惩罚样式
struct MirrorItemRowView: View {
  let item: NudgeItem
  var isCompact: Bool = false
  var onClear: (() -> Void)? = nil
  var onToggleComplete: (() -> Void)? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      leadingControl

      Text(item.content)
        .font(isCompact ? .callout : .subheadline)
        .foregroundStyle(textStyle)
        .strikethrough(item.status == .completed && item.kind != .completedLog, color: .secondary)
        .lineLimit(isCompact ? 2 : 3)
        .frame(maxWidth: .infinity, alignment: .leading)

      if let trailingLabel {
        Text(trailingLabel)
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.primary.opacity(0.05), in: Capsule())
      }
      if let onClear {
        Menu {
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
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("更多操作，\(item.content)")
      }
    }
    .padding(.vertical, isCompact ? 3 : 4)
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
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: isCompact ? 13 : 14))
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

    if let targetDate = item.targetDate {
      let formatted = Self.formatTargetDate(targetDate)
      // 绝不使用红色逾期样式；过点后仅以平静次要文案展示
      return targetDate < Date.now ? "原定 \(formatted)" : formatted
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
