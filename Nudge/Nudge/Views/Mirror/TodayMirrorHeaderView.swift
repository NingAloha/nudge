import Foundation
import SwiftUI

/// 展开时保留摘要和分类导航，只有记录区滚动。主窗口和菜单栏共用同一组数据。
struct TodayMirrorHeaderView: View {
  private enum Tab: String {
    case pending = "待办"
    case today = "今日完成"
    case history = "历史完成"
    case thoughts = "随想"
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var tab = Tab.pending
  @State private var contentHeight: CGFloat = 72
  let items: [NudgeItem]
  @Binding var isExpanded: Bool
  var isCompact: Bool = false
  var onClear: ((NudgeItem) -> Void)? = nil
  let onCorrect: (NudgeItem) -> Void
  let onToggleComplete: (NudgeItem) -> Void

  var body: some View {
    TimelineView(.everyMinute) { context in
      let now = Date.now
      let data = ScheduleOverview(items, now: now)
      if data.pending.isEmpty && data.today.isEmpty && data.thoughts.isEmpty && !data.hasHistory {
        HStack {
          Label(
            context.date.formatted(
              .dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))),
            systemImage: "calendar")
          Spacer()
          Text("暂无待办")
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .onAppear { isExpanded = false }
      } else {
        VStack(spacing: 0) {
          summary(data, now: now)
          if isExpanded {
            Divider().padding(.horizontal, 14)
            navigation(data)
            records(data, now: now)
          }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: isCompact ? 12 : 16))
        .overlay {
          RoundedRectangle(cornerRadius: isCompact ? 12 : 16)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
        .onAppear {
          if isExpanded && data.pending.isEmpty {
            tab = !data.today.isEmpty ? .today : data.hasHistory ? .history : .thoughts
          }
        }
        .onChange(of: data.thoughts.isEmpty) { _, empty in
          if tab == .thoughts && empty { tab = .pending }
        }
      }
    }
  }

  private func summary(_ data: ScheduleOverview, now: Date) -> some View {
    Button {
      HapticsManager.selection()
      if isExpanded {
        isExpanded = false
        return
      }
      if tab != .history || !data.hasHistory {
        if !data.pending.isEmpty {
          tab = .pending
        } else if !data.today.isEmpty {
          tab = .today
        } else if !data.thoughts.isEmpty {
          tab = .thoughts
        } else {
          tab = .history
        }
      }
      isExpanded = true
    } label: {
      HStack(spacing: 8) {
        if let focus = data.pending.first, focus.isOverdue(at: now) {
          Label("已逾期", systemImage: "clock").foregroundStyle(.red).fixedSize()
          Text(focus.content).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        } else {
          Image(systemName: data.pending.isEmpty ? "clock.arrow.circlepath" : "circle.dotted")
            .foregroundStyle(Color.accentColor)
          Text(headline(data, now: now)).lineLimit(1).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        Text("今日完成 \(data.today.count) · 待办 \(data.pending.count)")
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
        Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
          .rotationEffect(.degrees(isExpanded ? 180 : 0))
      }
      .font(isCompact ? .caption : .subheadline)
      .padding(.horizontal, isCompact ? 10 : 14).padding(.vertical, isCompact ? 9 : 11)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(isExpanded ? "已展开" : "已收起")
    .accessibilityHint(isExpanded ? "收起日程" : "展开待办、今日完成和历史完成")
  }

  private func headline(_ data: ScheduleOverview, now: Date) -> String {
    guard let focus = data.pending.first else {
      if !data.today.isEmpty { return "暂无待办" }
      return data.thoughts.isEmpty ? "查看历史完成" : "今日随想"
    }
    if let reminder = focus.reminderDate, reminder <= now, let target = focus.targetDate,
      target > now
    {
      return "\(DateResolver.formatDisplayTime(target)) 截止 · \(focus.content)"
    }
    if let time = focus.reminderDate ?? focus.targetDate {
      return "\(DateResolver.formatDisplayTime(time)) · \(focus.content)"
    }
    return focus.content
  }

  private func navigation(_ data: ScheduleOverview) -> some View {
    let tabs: [Tab] =
      data.thoughts.isEmpty
      ? [.pending, .today, .history] : [.pending, .today, .history, .thoughts]
    return ScrollView(.horizontal) {
      HStack(spacing: isCompact ? 6 : 10) {
        ForEach(tabs, id: \.self) { option in
          let selected = tab == option
          Button {
            tab = option
          } label: {
            Text(option.rawValue)
              .font(isCompact ? .caption : .subheadline)
              .fontWeight(selected ? .semibold : .regular)
              .foregroundStyle(selected ? Color.primary : .secondary)
              .fixedSize()
              .padding(.horizontal, 6)
              .frame(minWidth: ComposerLayout.buttonSide, minHeight: ComposerLayout.buttonSide)
              .contentShape(Rectangle())
              .overlay(alignment: .bottom) {
                if selected {
                  Capsule().fill(Color.accentColor).frame(width: 18, height: 2)
                }
              }
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      .padding(.horizontal, 10)
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func records(_ data: ScheduleOverview, now: Date) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        switch tab {
        case .pending: rows(data.pending, now: now, empty: "暂无待办")
        case .today: rows(data.today, now: now, empty: "今天还没有完成记录")
        case .thoughts: rows(data.thoughts, now: now, empty: "今天还没有随想")
        case .history:
          if !data.hasHistory { emptyLabel("今天之前还没有完成记录") }
          ForEach(data.history) { day in
            HStack {
              Text(
                day.id.formatted(
                  .dateTime.year().month().day().weekday().locale(Locale(identifier: "zh_CN"))))
              Spacer()
              Text("\(day.items.count) 项")
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
            rows(day.items, now: now, empty: "")
          }
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 6)
    }
    .scrollBounceBehavior(.basedOnSize)
    .onScrollGeometryChange(for: CGFloat.self) {
      $0.contentSize.height
    } action: { _, height in
      if height > 0 { contentHeight = height.rounded(.up) }
    }
    .frame(height: min(contentHeight, isCompact ? 128 : 202))
    .id(tab)
  }

  @ViewBuilder
  private func rows(_ entries: [NudgeItem], now: Date, empty: String) -> some View {
    if entries.isEmpty { emptyLabel(empty) }
    ForEach(entries) { item in
      MirrorItemRowView(
        item: item, now: now, isCompact: isCompact,
        onClear: onClear.map { clear in { clear(item) } }, onCorrect: { onCorrect(item) }
      ) { onToggleComplete(item) }
    }
  }

  private func emptyLabel(_ label: String) -> some View {
    Text(label).font(.subheadline).foregroundStyle(.secondary)
      .frame(maxWidth: .infinity).padding(.vertical, 16)
  }
}
