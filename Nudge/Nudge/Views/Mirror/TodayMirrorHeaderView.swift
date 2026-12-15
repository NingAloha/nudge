import Foundation
import SwiftUI

/// 顶部「今日双向时间镜」：默认收起为单行状态条，点击展开为「今日完成」与「待办」
struct TodayMirrorHeaderView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let items: [NudgeItem]
  @Binding var isExpanded: Bool
  var isCompact: Bool = false
  var onClear: ((NudgeItem) -> Void)? = nil
  let onToggleComplete: (NudgeItem) -> Void

  private var maxExpandedHeight: CGFloat {
    isCompact ? 172 : 248
  }

  private var todayFootprints: [NudgeItem] {
    items
      .filter { $0.isFootprint(on: .now) }
      .sorted { ($0.completedAt ?? $0.createdAt) < ($1.completedAt ?? $1.createdAt) }
  }

  private var activeActions: [NudgeItem] {
    items
      .filter { $0.isActiveAction }
      .sorted(by: NudgeItem.mirrorUrgencyComparator)
  }

  private var todayThoughts: [NudgeItem] {
    items
      .filter {
        $0.kind == .thought && $0.status == .active && Calendar.current.isDateInToday($0.createdAt)
      }
      .sorted { $0.createdAt < $1.createdAt }
  }

  private var topFocusItem: NudgeItem? {
    activeActions.first
  }

  var body: some View {
    if activeActions.isEmpty && todayFootprints.isEmpty && todayThoughts.isEmpty {
      HStack {
        Label(
          Date.now.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))),
          systemImage: "calendar")
        Spacer()
        Text("暂无待办")
      }
      .font(.subheadline)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      .onAppear { isExpanded = false }
    } else {
      summary
    }
  }

  private var summary: some View {
    VStack(alignment: .leading, spacing: 0) {
      collapsedBar

      if isExpanded {
        Divider()
          .opacity(0.6)
        expandedMirrorContent
          .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .clipped()
    .background(
      .ultraThinMaterial,
      in: RoundedRectangle(cornerRadius: isCompact ? 12 : 16, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: isCompact ? 12 : 16, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isExpanded)
  }

  private var collapsedBar: some View {
    Button {
      HapticsManager.selection()
      isExpanded.toggle()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: topFocusItem == nil ? "sun.max" : "circle.dotted")
          .font(.system(size: isCompact ? 13 : 14))
          .foregroundStyle(topFocusItem == nil ? .secondary : Color.accentColor)

        Text(collapsedHeadline)
          .font(isCompact ? .caption : .subheadline)
          .foregroundStyle(topFocusItem == nil ? .secondary : .primary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)

        Text("完成 \(todayFootprints.count) · 待办 \(activeActions.count)")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)

        Image(systemName: "chevron.down")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(isExpanded ? 180 : 0))
      }
      .padding(.horizontal, isCompact ? 12 : 14)
      .padding(.vertical, isCompact ? 9 : 11)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(isExpanded ? "已展开" : "已收起")
    .accessibilityHint(isExpanded ? "收起今日事项" : "查看待办和今日完成记录")
  }

  private var collapsedHeadline: String {
    guard let focus = topFocusItem else {
      return todayFootprints.isEmpty ? "今日随想" : "今日完成"
    }
    if let targetDate = focus.reminderDate ?? focus.targetDate {
      let timeText = DateResolver.formatDisplayTime(targetDate)
      return "\(timeText) · \(focus.content)"
    }
    return focus.content
  }

  private var expandedMirrorContent: some View {
    ViewThatFits(in: .vertical) {
      sections.fixedSize(horizontal: false, vertical: true)
      ScrollView { sections }.frame(height: maxExpandedHeight)
    }
    .frame(maxHeight: maxExpandedHeight, alignment: .top)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var sections: some View {
    VStack(alignment: .leading, spacing: 12) {
      section("待办", icon: "tray", entries: activeActions)
      section("今日完成", icon: "checkmark.circle", entries: todayFootprints)
      section("随想", icon: "sparkles", entries: todayThoughts)
    }
    .padding(isCompact ? 10 : 14)
  }

  @ViewBuilder
  private func section(_ title: String, icon: String, entries: [NudgeItem]) -> some View {
    if !entries.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Label(title, systemImage: icon)
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
          .accessibilityAddTraits(.isHeader)
        ForEach(entries) { item in
          MirrorItemRowView(item: item, isCompact: isCompact, onClear: { onClear?(item) }) {
            onToggleComplete(item)
          }
        }
      }
    }
  }
}
