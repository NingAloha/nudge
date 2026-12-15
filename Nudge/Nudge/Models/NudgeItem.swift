import Foundation
import SwiftData

/// 条目类型：严格对应 AI 从自然语言倾倒中拆解出的四种语义角色
nonisolated enum NudgeItemKind: String, Codable, Sendable, CaseIterable {
  /// 已完成足迹（如：“刚把脚本跑通了”）
  case completedLog
  /// 带时间锚点的待办（如：“下午三点前把实验报告发给学长”）
  case scheduledAction
  /// 无明确时间锚点的普通待办（如：“买猫粮”）
  case openAction
  /// 随想 / 轻松念头 / 情绪记录（如：“晚上想去吹吹风”）
  case thought

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    let normalized =
      raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .replacingOccurrences(of: "_", with: "")
      .replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: " ", with: "")

    switch normalized {
    case "completedlog", "completed", "done", "log", "footprint":
      self = .completedLog
    case "scheduledaction", "scheduled", "reminder", "alarm", "event":
      self = .scheduledAction
    case "openaction", "action", "todo", "task":
      self = .openAction
    case "thought", "note", "idea", "reflection":
      self = .thought
    default:
      self = .thought
    }
  }
}

/// 条目生命周期状态（无任何“overdue/逾期”惩罚状态）
nonisolated enum NudgeItemStatus: String, Codable, Sendable, CaseIterable {
  /// 进行中 / 待处理 / 活跃随想
  case active
  /// 已完成（completedLog 创建即为此状态）
  case completed
  /// 已主动延后（如推迟到明天，温和挂起）
  case deferred
  /// 用户决定不再做（软归档，保留对话语境）
  case dismissed
  case cleared
}

@Model
final class NudgeItem {
  var id: UUID = UUID()
  var kindRaw: String = ""
  var statusRaw: String = ""
  var statusBeforeTrash: String?
  var trashExpiresAt: Date?

  /// AI 提炼后的自然、简洁内容（如：“把实验报告发给学长”）
  var content: String = ""
  /// 可选：保留用户原话片段，供上下文理解
  var rawExcerpt: String?

  /// 事件目标时间锚点（仅 scheduledAction 通常有值，如 15:00）
  var targetDate: Date?
  /// 实际触发本地通知的时间（如 14:40；推迟时优先更新此值）
  var reminderDate: Date?

  /// AI 预先生成的真人朋友口吻提醒文案（如：“快三点了，实验报告发给学长了没？”）
  var nudgePrompt: String?
  /// 对应的 UNNotificationRequest identifier，用于精准取消或重设
  var notificationIdentifier: String?
  /// 记录被推迟次数，供 AI 调整后续催促的柔和度（绝不指责）
  var deferCount: Int = 0

  var createdAt: Date = Date()
  var updatedAt: Date = Date()
  var completedAt: Date?

  /// 首次产生该条目的对话消息（双向关联，删消息不连带删待办）
  var originMessage: ChatMessage?

  init(
    id: UUID = UUID(),
    kind: NudgeItemKind,
    content: String,
    rawExcerpt: String? = nil,
    targetDate: Date? = nil,
    reminderDate: Date? = nil,
    status: NudgeItemStatus? = nil,
    nudgePrompt: String? = nil,
    createdAt: Date = .now,
    originMessage: ChatMessage? = nil
  ) {
    let resolvedStatus = status ?? (kind == .completedLog ? .completed : .active)
    self.id = id
    self.kindRaw = kind.rawValue
    self.statusRaw = resolvedStatus.rawValue
    self.content = content
    self.rawExcerpt = rawExcerpt
    self.targetDate = targetDate
    self.reminderDate = reminderDate
    self.nudgePrompt = nudgePrompt
    self.notificationIdentifier = reminderDate != nil ? "nudge.item.\(id.uuidString)" : nil
    self.deferCount = 0
    self.createdAt = createdAt
    self.updatedAt = createdAt
    self.completedAt = resolvedStatus == .completed ? createdAt : nil
    self.originMessage = originMessage
  }

  // MARK: - Typed Accessors

  var kind: NudgeItemKind {
    get { NudgeItemKind(rawValue: kindRaw) ?? .thought }
    set { kindRaw = newValue.rawValue }
  }

  var status: NudgeItemStatus {
    get { NudgeItemStatus(rawValue: statusRaw) ?? .active }
    set { statusRaw = newValue.rawValue }
  }

  // MARK: - Domain Transitions

  func markCompleted(at date: Date = .now) {
    status = .completed
    completedAt = date
    updatedAt = date
    // 完成后由状态阻止调度，保留尚未触发的时间以支持撤销。
    if let reminderDate, reminderDate <= date { self.reminderDate = nil }
  }

  func undoCompletion(at date: Date = .now) {
    guard status == .completed, kind != .completedLog else { return }
    status = .active
    completedAt = nil
    updatedAt = date
    if let reminderDate, reminderDate <= date { self.reminderDate = nil }
  }

  func reschedule(
    targetDate newTarget: Date? = nil,
    reminderDate newReminder: Date?,
    nudgePrompt newPrompt: String? = nil,
    isDeferral: Bool = true,
    at date: Date = .now
  ) {
    if let newTarget {
      self.targetDate = newTarget
    } else if self.targetDate == nil, let newReminder {
      self.targetDate = newReminder
    }
    self.reminderDate = newReminder
    if newTarget != nil || newReminder != nil,
      (self.kind == .thought || self.kind == .openAction)
    {
      self.kind = .scheduledAction
    }
    if let newPrompt, !newPrompt.isEmpty {
      self.nudgePrompt = newPrompt
    }
    if self.notificationIdentifier == nil, newReminder != nil {
      self.notificationIdentifier = "nudge.item.\(id.uuidString)"
    }
    if isDeferral {
      self.deferCount += 1
    }
    self.status = .active
    self.completedAt = nil
    self.updatedAt = date
  }

  func markDeferred(at date: Date = .now) {
    status = .deferred
    deferCount += 1
    reminderDate = nil
    updatedAt = date
  }

  func markDismissed(at date: Date = .now) {
    status = .dismissed
    reminderDate = nil
    updatedAt = date
  }

  // MARK: - Today's Time Mirror Helpers

  /// 兼容缺少完成时间的旧活动记录。撤销、取消和回收站中的事项不计入完成数。
  var footprintDate: Date? {
    guard status == .completed else { return nil }
    return completedAt ?? (kind == .completedLog ? createdAt : nil)
  }

  func isFootprint(on day: Date = .now, calendar: Calendar = .current) -> Bool {
    guard let footprintDate else { return false }
    return calendar.isDate(footprintDate, inSameDayAs: day)
  }

  /// 是否属于「后面还有啥没干」的活跃行动项
  var isActiveAction: Bool {
    status == .active && (kind == .scheduledAction || kind == .openAction)
  }

  /// 逾期只反映未完成事项的目标时间。提前提醒或稍后再提醒均不改变截止时间。
  func isOverdue(at now: Date) -> Bool {
    guard isActiveAction, let targetDate else { return false }
    return targetDate < now
  }

  /// 供「今日双向时间镜」使用的紧迫度排序（有时间锚点的按时间升序，无时间锚点的按创建时间排后；无逾期惩罚）
  static func mirrorUrgencyComparator(_ lhs: NudgeItem, _ rhs: NudgeItem) -> Bool {
    switch (lhs.targetDate, rhs.targetDate) {
    case let (lDate?, rDate?):
      return lDate < rDate
    case (_?, nil):
      return true
    case (nil, _?):
      return false
    case (nil, nil):
      return lhs.createdAt < rhs.createdAt
    }
  }
}
