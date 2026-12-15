import Foundation
import SwiftData
import SwiftUI

/// 1 对 1 原生对话流：含首屏引导、示例短句、日期分隔与思考态
struct ChatTimelineView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let messages: [ChatMessage]
  let itemsByID: [UUID: NudgeItem]
  let isProcessing: Bool
  var isCompact: Bool = false
  var imageImport: ImageScheduleImport?
  let onSelectSuggestion: (String) -> Void
  let onRetryMessage: (ChatMessage) -> Void

  private static let bottomAnchorID = "nudge.chat.bottomAnchor"

  private var validMessages: [ChatMessage] {
    messages.filter { !$0.isDeleted && $0.modelContext != nil }
  }

  var body: some View {
    let rows = validMessages
    if rows.isEmpty && !isProcessing && imageImport?.started == nil {
      ScrollView {
        ChatWelcomeView(isCompact: isCompact) { prompt in
          HapticsManager.lightTap()
          onSelectSuggestion(prompt)
        }
      }
      .defaultScrollAnchor(.center, for: .alignment)
      .scrollBounceBehavior(.basedOnSize)
    } else {
      conversation(rows)
    }
  }

  private func conversation(_ rows: [ChatMessage]) -> some View {
    let insertion = imageImport?.started.map { start in
      rows.firstIndex { $0.createdAt > start } ?? rows.count
    }
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, message in
            if insertion == index, let imageImport { ImageScheduleTurn(importer: imageImport) }
            if index == 0
              || !Calendar.current.isDate(rows[index - 1].createdAt, inSameDayAs: message.createdAt)
            {
              dayDivider(for: message.createdAt)
            }
            MessageBubbleView(
              message: message,
              itemsByID: itemsByID,
              isCompact: isCompact,
              onRetry: message.deliveryState == .failed ? { onRetryMessage(message) } : nil
            )
          }

          if insertion == rows.count, let imageImport {
            ImageScheduleTurn(importer: imageImport)
          }

          if isProcessing {
            thinkingBubble
          }

          Color.clear
            .frame(height: 1)
            .id(Self.bottomAnchorID)
        }
        .padding(.horizontal, isCompact ? 12 : 16)
        .padding(.vertical, isCompact ? 10 : 14)
      }
      .scrollDismissesKeyboard(.interactively)
      .onAppear {
        scrollToBottom(proxy: proxy, animated: false)
      }
      .onChange(of: imageImport?.started) { _, _ in
        scrollToBottom(proxy: proxy, animated: true)
      }
      .onChange(of: imageImport?.reading) { _, _ in
        if insertion == rows.count { scrollToBottom(proxy: proxy, animated: true) }
      }
      .onChange(of: imageImport?.thumbnail != nil) { _, _ in
        if insertion == rows.count { scrollToBottom(proxy: proxy, animated: false) }
      }
      .onChange(of: messages.count) { _, _ in
        scrollToBottom(proxy: proxy, animated: true)
      }
      .onChange(of: isProcessing) { _, _ in
        scrollToBottom(proxy: proxy, animated: true)
      }
    }
  }

  private var thinkingBubble: some View {
    HStack(spacing: 8) {
      ProgressView()
        .controlSize(.small)
      Text("正在整理…")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(Color.primary.opacity(0.05), in: Capsule())
  }

  private func dayDivider(for date: Date) -> some View {
    Text(Self.dayLabel(for: date))
      .font(.caption2.weight(.medium))
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .center)
      .padding(.vertical, 4)
  }

  private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
    if animated && !reduceMotion {
      withAnimation(.easeOut(duration: 0.22)) {
        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
      }
    } else {
      proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
    }
  }

  private static func dayLabel(for date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return "今天" }
    if calendar.isDateInYesterday(date) { return "昨天" }
    let df = DateFormatter()
    df.locale = Locale(identifier: "zh_CN")
    df.dateFormat = "M月d日"
    return df.string(from: date)
  }
}
