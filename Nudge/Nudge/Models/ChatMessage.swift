import Foundation
import SwiftData

nonisolated enum ChatMessageRole: String, Codable, Sendable {
  case user
  case assistant
}

/// 消息来源：让锁屏回复与主动催促也自然融入同一条 1 对 1 对话流
nonisolated enum ChatMessageSource: String, Codable, Sendable {
  /// 主窗口对话输入 / 回复
  case chat
  /// macOS 菜单栏迷你窗口
  case menuBar
  /// 用户直接在通知横幅 / 锁屏输入框回复
  case notificationReply
  /// Nudge 主动发出的提醒通知（投递/交互后同步落入对话流）
  case proactiveNudge
}

nonisolated enum ChatDeliveryState: String, Codable, Sendable {
  case sending
  case delivered
  case failed
}

nonisolated enum ChatActionCapsuleKind: String, Codable, Sendable {
  case createdFootprint
  case createdReminder
  case createdOpenAction
  case createdThought
  case completed
  case rescheduled
  case deferred
  case dismissed
  case updatedContent
  case reactivated
}

/// 不可变的操作胶囊快照：忠实记录本轮对话执行当下的条目变更，不随后续改期/完成而变化
nonisolated struct ChatActionCapsule: Codable, Sendable, Identifiable {
  let id: UUID
  let itemID: UUID
  let actionKind: ChatActionCapsuleKind
  let title: String
  let timeText: String?

  init(
    id: UUID = UUID(),
    itemID: UUID,
    actionKind: ChatActionCapsuleKind,
    title: String,
    timeText: String? = nil
  ) {
    self.id = id
    self.itemID = itemID
    self.actionKind = actionKind
    self.title = title
    self.timeText = timeText
  }
}

@Model
final class ChatMessage {
  var id: UUID = UUID()
  var roleRaw: String = ""
  var sourceRaw: String = ""
  var deliveryStateRaw: String = ""

  var content: String = ""
  var createdAt: Date = Date()

  /// 本条消息解析生成的 NudgeItem（统一挂在 AI 回复消息上便于气泡下方展示胶囊）
  @Relationship(deleteRule: .nullify, inverse: \NudgeItem.originMessage)
  var linkedItems: [NudgeItem]?

  /// 本轮对话中被“更新/完成/推迟”的已有条目 ID（纯字符串逗号分隔持久化，避免 SwiftData Transformable 数组崩溃）
  var mutatedItemIDsRaw: String = ""

  /// 本轮对话执行创建或更新的不可变胶囊快照 JSON，确保历史气泡忠实呈现当时操作轨迹
  var actionCapsulesJSON: String = ""

  /// 若本轮 AI 判定用户在询问今日进度（如“今天还剩啥没干”），可引导 UI 轻触时间镜
  var highlightsMirror: Bool = false

  /// 请求失败时保存简要错误信息，支持点击重试
  var errorMessage: String?

  init(
    id: UUID = UUID(),
    role: ChatMessageRole,
    content: String,
    source: ChatMessageSource = .chat,
    deliveryState: ChatDeliveryState = .delivered,
    createdAt: Date = .now,
    mutatedItemIDs: [UUID] = [],
    actionCapsules: [ChatActionCapsule] = [],
    highlightsMirror: Bool = false,
    errorMessage: String? = nil
  ) {
    self.id = id
    self.roleRaw = role.rawValue
    self.sourceRaw = source.rawValue
    self.deliveryStateRaw = deliveryState.rawValue
    self.content = content
    self.createdAt = createdAt
    self.mutatedItemIDsRaw = mutatedItemIDs.map(\.uuidString).joined(separator: ",")
    self.actionCapsulesJSON = Self.encodeCapsules(actionCapsules)
    self.highlightsMirror = highlightsMirror
    self.errorMessage = errorMessage
  }

  var role: ChatMessageRole {
    get { ChatMessageRole(rawValue: roleRaw) ?? .user }
    set { roleRaw = newValue.rawValue }
  }

  var source: ChatMessageSource {
    get { ChatMessageSource(rawValue: sourceRaw) ?? .chat }
    set { sourceRaw = newValue.rawValue }
  }

  var deliveryState: ChatDeliveryState {
    get { ChatDeliveryState(rawValue: deliveryStateRaw) ?? .delivered }
    set { deliveryStateRaw = newValue.rawValue }
  }

  var mutatedItemIDs: [UUID] {
    get {
      guard !mutatedItemIDsRaw.isEmpty else { return [] }
      return
        mutatedItemIDsRaw
        .split(separator: ",")
        .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    set {
      mutatedItemIDsRaw = newValue.map(\.uuidString).joined(separator: ",")
    }
  }

  var actionCapsules: [ChatActionCapsule] {
    get {
      guard !actionCapsulesJSON.isEmpty,
        let data = actionCapsulesJSON.data(using: .utf8),
        let decoded = try? JSONDecoder().decode([ChatActionCapsule].self, from: data)
      else {
        return []
      }
      return decoded
    }
    set {
      actionCapsulesJSON = Self.encodeCapsules(newValue)
    }
  }

  private static func encodeCapsules(_ capsules: [ChatActionCapsule]) -> String {
    guard !capsules.isEmpty,
      let data = try? JSONEncoder().encode(capsules),
      let json = String(data: data, encoding: .utf8)
    else {
      return ""
    }
    return json
  }
}
