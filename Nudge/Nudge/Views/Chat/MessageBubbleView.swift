import Foundation
import SwiftData
import SwiftUI

/// 单条对话气泡 + 轻量结构化条目胶囊回显
struct MessageBubbleView: View {
  @Environment(AppEnvironment.self) private var environment
  let message: ChatMessage
  let itemsByID: [UUID: NudgeItem]
  var isCompact: Bool = false
  var onRetry: (() -> Void)? = nil

  private var isUser: Bool {
    message.role == .user
  }

  private var linkedAndMutatedPills: [ItemPillModel] {
    guard !message.isDeleted, message.modelContext != nil else {
      return []
    }

    // 优先渲染写入当下的不可变胶囊快照，确保历史消息忠实记录每一步变更轨迹
    let snapshots = message.actionCapsules
    if !snapshots.isEmpty {
      return snapshots.map { ItemPillModel(capsule: $0) }
    }

    // 兼容早期未保存快照的历史消息
    var pills: [ItemPillModel] = []
    var seenIDs = Set<UUID>()

    for item in message.linkedItems ?? [] where !item.isDeleted && item.modelContext != nil {
      seenIDs.insert(item.id)
      pills.append(ItemPillModel(item: item, isMutation: false))
    }

    for mutatedID in message.mutatedItemIDs where !seenIDs.contains(mutatedID) {
      if let item = itemsByID[mutatedID], !item.isDeleted, item.modelContext != nil {
        seenIDs.insert(item.id)
        pills.append(ItemPillModel(item: item, isMutation: true))
      }
    }
    return pills
  }

  var body: some View {
    if message.isDeleted || message.modelContext == nil {
      EmptyView()
    } else {
      bubbleContent
    }
  }

  private var bubbleContent: some View {
    VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
      if let sourceLabel {
        Text(sourceLabel)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 4)
      }

      HStack {
        if isUser { Spacer(minLength: isCompact ? 32 : 64) }

        VStack(alignment: .leading, spacing: 6) {
          Group {
            if !isUser, !message.content.contains("这样安排可以吗"),
              let styled = try? AttributedString(
                markdown: message.content,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            {
              Text(styled)
            } else {
              Text(message.content)
            }
          }
          .font(isCompact ? .callout : .body)
          .foregroundStyle(.primary)
          .lineSpacing(2)
          .textSelection(.enabled)

          if environment.orchestrator.confirmationMessageID == message.id {
            HStack(spacing: 8) {
              Button(environment.orchestrator.isClearingChat ? "取消" : "先不改") {
                Task { await environment.orchestrator.respond(to: message.id, confirmed: false) }
              }.buttonStyle(.bordered)
              Button(
                environment.orchestrator.isClearingChat ? "清空对话" : "确认",
                role: environment.orchestrator.isClearingChat ? .destructive : nil
              ) {
                Task { await environment.orchestrator.respond(to: message.id, confirmed: true) }
              }.buttonStyle(.borderedProminent)
            }
            #if os(iOS)
              .controlSize(.large)
            #else
              .controlSize(.regular)
            #endif
            .disabled(environment.orchestrator.isProcessing)
            .padding(.top, 4)
          }

          if message.deliveryState == .failed {
            HStack(spacing: 8) {
              if let errorMessage = message.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
              }
              if let onRetry {
                Button {
                  onRetry()
                } label: {
                  Label("重试", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
              }
            }
          }
        }
        .padding(.horizontal, isCompact ? 11 : 14)
        .padding(.vertical, isCompact ? 8 : 10)
        .background(bubbleBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        if !isUser { Spacer(minLength: isCompact ? 24 : 56) }
      }

      if environment.orchestrator.undoMessageID == message.id {
        Button {
          environment.orchestrator.undoLastChange(message.id)
        } label: {
          Label("撤销", systemImage: "arrow.uturn.backward").font(.caption)
            .padding(.horizontal, 6).padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("撤销刚才的操作")
      }
      if !isUser, !linkedAndMutatedPills.isEmpty,
        !(message.content.hasPrefix("好，") && message.content.contains("提醒你"))
      {
        VStack(alignment: .leading, spacing: 5) {
          ForEach(linkedAndMutatedPills) { pill in
            HStack(spacing: 4) {
              Image(systemName: pill.icon)
                .font(.caption2)
              Text(pill.text)
                .font(.caption2)
                .lineLimit(2)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
  }

  private var bubbleBackground: some ShapeStyle {
    if isUser {
      return AnyShapeStyle(Color.accentColor.opacity(0.16))
    }
    return AnyShapeStyle(Color.primary.opacity(0.06))
  }

  private var sourceLabel: String? {
    switch message.source {
    case .chat:
      return nil
    case .menuBar:
      return isUser ? "来自菜单栏" : nil
    case .notificationReply:
      return isUser ? "来自通知回复" : nil
    case .proactiveNudge:
      return "发消息提醒你"
    }
  }
}

private struct ItemPillModel: Identifiable {
  let id: UUID
  let icon: String
  let text: String

  init(capsule: ChatActionCapsule) {
    self.id = capsule.id
    switch capsule.actionKind {
    case .createdFootprint:
      self.icon = "checkmark.circle.fill"
      self.text = "已记足迹：\(capsule.title)"
    case .createdReminder:
      self.icon = "bell.fill"
      if let timeText = capsule.timeText {
        self.text = "\(timeText) 提醒：\(capsule.title)"
      } else {
        self.text = "已定提醒：\(capsule.title)"
      }
    case .createdOpenAction:
      self.icon = "circle"
      self.text = "已记待办：\(capsule.title)"
    case .createdThought:
      self.icon = "sparkles"
      self.text = "随想：\(capsule.title)"
    case .completed:
      self.icon = "checkmark.circle.fill"
      self.text = "已搞定：\(capsule.title)"
    case .rescheduled:
      self.icon = "bell.fill"
      if let timeText = capsule.timeText {
        self.text = "改期 \(timeText)：\(capsule.title)"
      } else {
        self.text = "已改期：\(capsule.title)"
      }
    case .deferred:
      self.icon = "clock.arrow.circlepath"
      self.text = "已延后：\(capsule.title)"
    case .dismissed:
      self.icon = "minus.circle"
      self.text = "已划掉：\(capsule.title)"
    case .updatedContent:
      self.icon = "pencil"
      self.text = "已更新：\(capsule.title)"
    case .reactivated:
      self.icon = "arrow.uturn.backward.circle"
      self.text = "已恢复：\(capsule.title)"
    }
  }

  init(item: NudgeItem, isMutation: Bool) {
    self.id = item.id

    if isMutation {
      switch item.status {
      case .completed:
        self.icon = "checkmark.circle.fill"
        self.text = "已搞定：\(item.content)"
      case .deferred:
        self.icon = "clock.arrow.circlepath"
        self.text = "已延后：\(item.content)"
      case .cleared:
        self.icon = "trash"
        self.text = "已移至回收站"
      case .dismissed:
        self.icon = "minus.circle"
        self.text = "已划掉：\(item.content)"
      case .active:
        if let time = item.reminderDate ?? item.targetDate {
          self.icon = "bell.fill"
          self.text = "改期 \(Self.formatPillTime(time))：\(item.content)"
        } else {
          self.icon = "pencil"
          self.text = "已更新：\(item.content)"
        }
      }
      return
    }

    switch item.kind {
    case .completedLog:
      self.icon = "checkmark.circle.fill"
      self.text = "已记足迹：\(item.content)"
    case .scheduledAction:
      self.icon = "bell.fill"
      if let time = item.reminderDate ?? item.targetDate {
        self.text = "\(Self.formatPillTime(time)) 提醒：\(item.content)"
      } else {
        self.text = "已定提醒：\(item.content)"
      }
    case .openAction:
      self.icon = "circle"
      self.text = "已记待办：\(item.content)"
    case .thought:
      self.icon = "sparkles"
      self.text = "随想：\(item.content)"
    }
  }

  private static func formatPillTime(_ date: Date) -> String {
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
