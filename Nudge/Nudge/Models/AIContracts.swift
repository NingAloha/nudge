import Foundation

/// 内置常见 OpenAI 兼容端点预设
nonisolated enum AIProviderPreset: String, CaseIterable, Identifiable, Codable, Sendable {
  case openai
  case deepseek
  case openrouter
  case custom

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .openai: "OpenAI"
    case .deepseek: "DeepSeek"
    case .openrouter: "OpenRouter"
    case .custom: "自定义 (OpenAI 兼容)"
    }
  }

  var defaultBaseURL: String {
    switch self {
    case .openai: "https://api.openai.com/v1"
    case .deepseek: "https://api.deepseek.com/v1"
    case .openrouter: "https://openrouter.ai/api/v1"
    case .custom: "https://api.openai.com/v1"
    }
  }

  var defaultModel: String {
    switch self {
    case .openai: "gpt-4o-mini"
    case .deepseek: "deepseek-chat"
    case .openrouter: "openai/gpt-4o-mini"
    case .custom: "gpt-4o-mini"
    }
  }

  var suggestedModels: [String] {
    switch self {
    case .openai: ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4o"]
    case .deepseek: ["deepseek-chat", "deepseek-reasoner"]
    case .openrouter:
      ["openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet", "deepseek/deepseek-chat"]
    case .custom: []
    }
  }

  /// DeepSeek 官方当前优先支持 json_object；OpenAI / OpenRouter 等优先尝试 strict json_schema 并支持自动降级
  var prefersStrictJSONSchema: Bool {
    switch self {
    case .openai, .openrouter, .custom: true
    case .deepseek: false
    }
  }
}

/// 结构化时间规格：由模型输出相对时长、基于原定时间的偏移或日历时刻，再由 Swift DateResolver 确定性计算 Date
nonisolated struct TimeSpec: Codable, Sendable {
  let mode: String
  let hours: Int?
  let minutes: Int?
  let seconds: Int?
  let deltaHours: Int?
  let deltaMinutes: Int?
  let deltaSeconds: Int?
  let dayOffset: Int?
  let hour: Int?
  let minute: Int?

  enum CodingKeys: String, CodingKey {
    case mode
    case hours
    case minutes
    case seconds
    case deltaHours = "delta_hours"
    case deltaMinutes = "delta_minutes"
    case deltaSeconds = "delta_seconds"
    case dayOffset = "day_offset"
    case hour
    case minute
  }

  init(
    mode: String,
    hours: Int? = nil,
    minutes: Int? = nil,
    seconds: Int? = nil,
    deltaHours: Int? = nil,
    deltaMinutes: Int? = nil,
    deltaSeconds: Int? = nil,
    dayOffset: Int? = nil,
    hour: Int? = nil,
    minute: Int? = nil
  ) {
    self.mode = mode
    self.hours = hours
    self.minutes = minutes
    self.seconds = seconds
    self.deltaHours = deltaHours
    self.deltaMinutes = deltaMinutes
    self.deltaSeconds = deltaSeconds
    self.dayOffset = dayOffset
    self.hour = hour
    self.minute = minute
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.mode = try container.decode(String.self, forKey: .mode)
    self.hours = try container.decodeIfPresent(Int.self, forKey: .hours)
    self.minutes = try container.decodeIfPresent(Int.self, forKey: .minutes)
    self.seconds = try container.decodeIfPresent(Int.self, forKey: .seconds)
    self.deltaHours = try container.decodeIfPresent(Int.self, forKey: .deltaHours)
    self.deltaMinutes = try container.decodeIfPresent(Int.self, forKey: .deltaMinutes)
    self.deltaSeconds = try container.decodeIfPresent(Int.self, forKey: .deltaSeconds)
    self.dayOffset = try container.decodeIfPresent(Int.self, forKey: .dayOffset)
    self.hour = try container.decodeIfPresent(Int.self, forKey: .hour)
    self.minute = try container.decodeIfPresent(Int.self, forKey: .minute)
  }
}

/// OpenAI Tool Calling 单次函数调用描述
nonisolated struct AIToolCallDTO: Codable, Sendable {
  let id: String
  let name: String
  let argumentsJSON: String

  func toOpenAIDictionary() -> [String: Any] {
    [
      "id": id,
      "type": "function",
      "function": [
        "name": name,
        "arguments": argumentsJSON,
      ],
    ]
  }
}

/// 发送给 OpenAI 兼容 `/chat/completions` 的单条消息（兼容 system / user / assistant(tool_calls) / tool）
nonisolated struct AIChatTurnMessage: Codable, Sendable {
  let role: String
  let content: String?
  let toolCalls: [AIToolCallDTO]?
  let toolCallID: String?
  let name: String?

  init(role: String, content: String) {
    self.role = role
    self.content = content
    self.toolCalls = nil
    self.toolCallID = nil
    self.name = nil
  }

  private init(
    role: String,
    content: String?,
    toolCalls: [AIToolCallDTO]?,
    toolCallID: String?,
    name: String?
  ) {
    self.role = role
    self.content = content
    self.toolCalls = toolCalls
    self.toolCallID = toolCallID
    self.name = name
  }

  static func assistantToolCalls(content: String?, toolCalls: [AIToolCallDTO]) -> AIChatTurnMessage
  {
    AIChatTurnMessage(
      role: "assistant", content: content, toolCalls: toolCalls, toolCallID: nil, name: nil)
  }

  static func toolResult(toolCallID: String, name: String, content: String) -> AIChatTurnMessage {
    AIChatTurnMessage(
      role: "tool", content: content, toolCalls: nil, toolCallID: toolCallID, name: name)
  }

  func toOpenAIDictionary() -> [String: Any] {
    var dict: [String: Any] = ["role": role]
    if let content {
      dict["content"] = content
    } else if role == "assistant" {
      dict["content"] = NSNull()
    }
    if let toolCalls, !toolCalls.isEmpty {
      dict["tool_calls"] = toolCalls.map { $0.toOpenAIDictionary() }
    }
    if let toolCallID {
      dict["tool_call_id"] = toolCallID
    }
    if let name, role == "tool" {
      dict["name"] = name
    }
    return dict
  }
}

/// 单步 Tool-Calling 请求的返回结果
nonisolated struct AICompletionStepResult: Sendable {
  let content: String?
  let toolCalls: [AIToolCallDTO]
  let finishReason: String?

  var hasToolCalls: Bool {
    !toolCalls.isEmpty
  }
}

/// 供 PromptBuilder 使用的 NudgeItem 值快照（脱离 SwiftData 上下文，线程安全）
nonisolated struct NudgeContextItemSnapshot: Sendable {
  let id: UUID
  let kind: NudgeItemKind
  let status: NudgeItemStatus
  let content: String
  let targetDate: Date?
  let reminderDate: Date?
  let nudgePrompt: String?
  let deferCount: Int
  let createdAt: Date
  let completedAt: Date?

  init(
    id: UUID,
    kind: NudgeItemKind,
    status: NudgeItemStatus,
    content: String,
    targetDate: Date? = nil,
    reminderDate: Date? = nil,
    nudgePrompt: String? = nil,
    deferCount: Int = 0,
    createdAt: Date = .now,
    completedAt: Date? = nil
  ) {
    self.id = id
    self.kind = kind
    self.status = status
    self.content = content
    self.targetDate = targetDate
    self.reminderDate = reminderDate
    self.nudgePrompt = nudgePrompt
    self.deferCount = deferCount
    self.createdAt = createdAt
    self.completedAt = completedAt
  }
}

/// 供 PromptBuilder 使用的近期对话历史快照
nonisolated struct NudgeChatHistorySnapshot: Sendable {
  let role: ChatMessageRole
  let content: String
  let source: ChatMessageSource
  let createdAt: Date
}

/// Structured Outputs 返回的顶层响应 DTO
nonisolated struct NudgeTurnResponseDTO: Codable, Sendable {
  let assistantReply: String
  let createdItems: [CreatedNudgeItemDTO]
  let itemUpdates: [NudgeItemUpdateDTO]
  let suggestMirrorGlance: Bool

  enum CodingKeys: String, CodingKey {
    case assistantReply = "assistant_reply"
    case createdItems = "created_items"
    case itemUpdates = "item_updates"
    case suggestMirrorGlance = "suggest_mirror_glance"
  }

  init(
    assistantReply: String,
    createdItems: [CreatedNudgeItemDTO] = [],
    itemUpdates: [NudgeItemUpdateDTO] = [],
    suggestMirrorGlance: Bool = false
  ) {
    self.assistantReply = assistantReply
    self.createdItems = createdItems
    self.itemUpdates = itemUpdates
    self.suggestMirrorGlance = suggestMirrorGlance
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.assistantReply = try container.decodeIfPresent(String.self, forKey: .assistantReply) ?? ""
    self.createdItems =
      try container.decodeIfPresent([CreatedNudgeItemDTO].self, forKey: .createdItems) ?? []
    self.itemUpdates =
      try container.decodeIfPresent([NudgeItemUpdateDTO].self, forKey: .itemUpdates) ?? []
    self.suggestMirrorGlance =
      try container.decodeIfPresent(Bool.self, forKey: .suggestMirrorGlance) ?? false
  }
}

nonisolated struct CreatedNudgeItemDTO: Codable, Sendable {
  let kind: NudgeItemKind
  let content: String
  let rawExcerpt: String?
  let targetTimeISO: String?
  let reminderTimeISO: String?
  let nudgePrompt: String?

  enum CodingKeys: String, CodingKey {
    case kind
    case content
    case rawExcerpt = "raw_excerpt"
    case targetTimeISO = "target_time_iso"
    case reminderTimeISO = "reminder_time_iso"
    case nudgePrompt = "nudge_prompt"
  }

  init(
    kind: NudgeItemKind,
    content: String,
    rawExcerpt: String? = nil,
    targetTimeISO: String? = nil,
    reminderTimeISO: String? = nil,
    nudgePrompt: String? = nil
  ) {
    self.kind = kind
    self.content = content
    self.rawExcerpt = rawExcerpt
    self.targetTimeISO = targetTimeISO
    self.reminderTimeISO = reminderTimeISO
    self.nudgePrompt = nudgePrompt
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.kind = try container.decodeIfPresent(NudgeItemKind.self, forKey: .kind) ?? .thought
    self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
    self.rawExcerpt = try container.decodeIfPresent(String.self, forKey: .rawExcerpt)
    self.targetTimeISO = try container.decodeIfPresent(String.self, forKey: .targetTimeISO)
    self.reminderTimeISO = try container.decodeIfPresent(String.self, forKey: .reminderTimeISO)
    self.nudgePrompt = try container.decodeIfPresent(String.self, forKey: .nudgePrompt)
  }
}

nonisolated enum NudgeItemUpdateAction: String, Codable, Sendable {
  case complete
  case reschedule
  case deferItem = "defer"
  case dismiss
  case updateContent = "update_content"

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
    case "complete", "completed", "done", "finish", "finished":
      self = .complete
    case "reschedule", "snooze", "postpone", "delay", "reactivate", "restore", "reopen":
      self = .reschedule
    case "defer", "deferred", "hold":
      self = .deferItem
    case "dismiss", "dismissed", "cancel", "canceled", "cancelled", "delete", "remove", "drop":
      self = .dismiss
    case "updatecontent", "update", "edit", "rename", "modify":
      self = .updateContent
    default:
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "未知操作")
    }
  }
}

nonisolated struct NudgeItemUpdateDTO: Codable, Sendable {
  let itemID: String
  let action: NudgeItemUpdateAction
  let updatedContent: String?
  let newTargetTimeISO: String?
  let newReminderTimeISO: String?
  let newNudgePrompt: String?

  enum CodingKeys: String, CodingKey {
    case itemID = "item_id"
    case action
    case updatedContent = "updated_content"
    case newTargetTimeISO = "new_target_time_iso"
    case newReminderTimeISO = "new_reminder_time_iso"
    case newNudgePrompt = "new_nudge_prompt"
  }

  init(
    itemID: String,
    action: NudgeItemUpdateAction,
    updatedContent: String? = nil,
    newTargetTimeISO: String? = nil,
    newReminderTimeISO: String? = nil,
    newNudgePrompt: String? = nil
  ) {
    self.itemID = itemID
    self.action = action
    self.updatedContent = updatedContent
    self.newTargetTimeISO = newTargetTimeISO
    self.newReminderTimeISO = newReminderTimeISO
    self.newNudgePrompt = newNudgePrompt
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.itemID = try container.decodeIfPresent(String.self, forKey: .itemID) ?? ""
    self.action = try container.decode(NudgeItemUpdateAction.self, forKey: .action)
    self.updatedContent = try container.decodeIfPresent(String.self, forKey: .updatedContent)
    self.newTargetTimeISO = try container.decodeIfPresent(String.self, forKey: .newTargetTimeISO)
    self.newReminderTimeISO = try container.decodeIfPresent(
      String.self, forKey: .newReminderTimeISO)
    self.newNudgePrompt = try container.decodeIfPresent(String.self, forKey: .newNudgePrompt)
  }
}

/// 统一的本地 ISO-8601 时间解析与格式化工具
nonisolated enum NudgeDateParser {
  static func formatLocalISO(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = timeZone
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }

  static func parseISO(_ raw: String?, timeZone: TimeZone = .current) -> Date? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return nil
    }

    let withFractional = ISO8601DateFormatter()
    withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = withFractional.date(from: trimmed) {
      return date
    }

    let internet = ISO8601DateFormatter()
    internet.formatOptions = [.withInternetDateTime]
    if let date = internet.date(from: trimmed) {
      return date
    }

    // 兼容部分模型省略时区偏移的本地时间字符串（如 "2026-12-09T15:00:00"）
    let localFormats = [
      "yyyy-MM-dd'T'HH:mm:ss",
      "yyyy-MM-dd'T'HH:mm",
      "yyyy-MM-dd HH:mm:ss",
      "yyyy-MM-dd HH:mm",
    ]
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.timeZone = timeZone
    for format in localFormats {
      df.dateFormat = format
      if let date = df.date(from: trimmed) {
        return date
      }
    }

    return nil
  }
}
