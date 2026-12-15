import Foundation

/// 根据给定的当前时间和日历，把结构化时间描述换算为本地日程。
nonisolated enum DateResolver {
  struct ResolvedSchedule: Sendable {
    let targetDate: Date
    let reminderDate: Date
    let rolledOverToTomorrow: Bool
  }

  enum ResolutionError: LocalizedError, Sendable {
    case invalidRelativeDuration
    case invalidCalendarComponents(String)
    case unsupportedMode(String)

    var errorDescription: String? {
      switch self {
      case .invalidRelativeDuration:
        "relative 模式必须提供大于 0 的 hours、minutes 或 seconds。"
      case let .invalidCalendarComponents(detail):
        "calendar 模式参数无效：\(detail)"
      case let .unsupportedMode(mode):
        "不支持的 time_spec.mode：\(mode)"
      }
    }
  }

  static func resolve(
    spec: TimeSpec,
    isDeadline: Bool = false,
    baseDate: Date? = nil,
    now: Date = .now,
    calendar: Calendar = .current
  ) -> Result<ResolvedSchedule, ResolutionError> {
    let normalizedMode = spec.mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    let relative = [spec.hours, spec.minutes, spec.seconds].compactMap { $0 }
    let shift = [spec.deltaHours, spec.deltaMinutes, spec.deltaSeconds].compactMap { $0 }
    let clock = [spec.dayOffset, spec.hour, spec.minute].compactMap { $0 }
    guard (relative + shift).allSatisfy({ (-315_360_000...315_360_000).contains($0) }) else {
      return .failure(.invalidRelativeDuration)
    }
    switch normalizedMode {
    case "relative":
      guard shift.isEmpty, clock.isEmpty, relative.allSatisfy({ $0 >= 0 }) else {
        return .failure(.invalidRelativeDuration)
      }
      let totalSeconds = (spec.hours ?? 0) * 3600 + (spec.minutes ?? 0) * 60 + (spec.seconds ?? 0)
      guard (1...315_360_000).contains(totalSeconds) else {
        return .failure(.invalidRelativeDuration)
      }
      let clamped = TimeInterval(totalSeconds)
      let target = now.addingTimeInterval(clamped)
      return .success(
        ResolvedSchedule(
          targetDate: target,
          reminderDate: target,
          rolledOverToTomorrow: !calendar.isDate(now, inSameDayAs: target)
        ))

    case "shift":
      guard let anchor = baseDate, relative.isEmpty, clock.isEmpty else {
        return .failure(.invalidRelativeDuration)
      }
      let delta =
        (spec.deltaHours ?? 0) * 3600 + (spec.deltaMinutes ?? 0) * 60 + (spec.deltaSeconds ?? 0)
      let target = anchor.addingTimeInterval(TimeInterval(delta))
      guard delta != 0, abs(delta) <= 315_360_000, target > now else {
        return .failure(.invalidRelativeDuration)
      }

      let reminder = isDeadline ? deadlineReminder(for: target, now: now) : target

      return .success(
        ResolvedSchedule(
          targetDate: target,
          reminderDate: reminder,
          rolledOverToTomorrow: !calendar.isDate(now, inSameDayAs: target)
        ))

    case "calendar":
      guard let hour = spec.hour, (0...23).contains(hour) else {
        return .failure(.invalidCalendarComponents("hour 必须在 0~23 之间"))
      }
      let minute = spec.minute ?? 0
      guard (0...59).contains(minute) else {
        return .failure(.invalidCalendarComponents("minute 必须在 0~59 之间"))
      }

      guard relative.isEmpty, shift.isEmpty, let dayOffset = spec.dayOffset,
        (0...3650).contains(dayOffset)
      else {
        return .failure(.invalidCalendarComponents("日期不明确"))
      }
      let startOfToday = calendar.startOfDay(for: now)
      guard let baseDay = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday) else {
        return .failure(.invalidCalendarComponents("无法计算目标日期"))
      }

      var components = calendar.dateComponents([.year, .month, .day], from: baseDay)
      components.hour = hour
      components.minute = minute
      components.second = 0

      guard let target = calendar.date(from: components), target > now,
        calendar.date(target, matchesComponents: components)
      else {
        return .failure(.invalidCalendarComponents("时间不存在或已经过去"))
      }

      let reminder = isDeadline ? deadlineReminder(for: target, now: now) : target

      return .success(
        ResolvedSchedule(
          targetDate: target,
          reminderDate: reminder,
          rolledOverToTomorrow: false
        ))

    default:
      return .failure(.unsupportedMode(spec.mode))
    }
  }

  /// 临近截止时缩短等待时间。按落库的秒级精度计算，避免提示与实际调度相差一秒。
  static func deadlineReminder(for target: Date, now: Date) -> Date {
    let remaining = target.timeIntervalSince(now)
    if remaining > 25 * 60 { return target.addingTimeInterval(-20 * 60) }
    let delay = min(300, remaining / 2)
    return Date(
      timeIntervalSince1970: now.addingTimeInterval(delay).timeIntervalSince1970.rounded(.down))
  }

  static func leadDescription(target: Date, reminder: Date) -> String {
    let seconds = Int(target.timeIntervalSince(reminder).rounded())
    guard seconds > 0 else { return "准时" }
    let units = [
      (seconds / 86400, "天"), (seconds / 3600 % 24, "小时"),
      (seconds / 60 % 60, "分钟"), (seconds % 60, "秒"),
    ]
    return "提前 " + units.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
  }

  static func deadlineDescription(target: Date, reminder: Date, now: Date = .now) -> String {
    let end = formatDisplayTime(target, now: now)
    let start = formatDisplayTime(reminder, now: now)
    return "\(end) 截止，\(leadDescription(target: target, reminder: reminder))提醒（\(start)）"
  }

  static func formatDisplayTime(_ date: Date, now: Date = .now, calendar: Calendar = .current)
    -> String
  {
    let interval = abs(date.timeIntervalSince(now))
    let clock = calendar.component(.second, from: date) == 0 ? "HH:mm" : "HH:mm:ss"
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")

    if calendar.isDate(date, inSameDayAs: now) {
      formatter.dateFormat = interval < 120 ? "HH:mm:ss" : clock
      return formatter.string(from: date)
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(date, inSameDayAs: tomorrow)
    {
      formatter.dateFormat = clock
      return "明天 \(formatter.string(from: date))"
    }
    let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
    formatter.dateFormat = (sameYear ? "M月d日 " : "yyyy年M月d日 ") + clock
    return formatter.string(from: date)
  }
}

// MARK: - Tool Argument DTOs

private nonisolated struct LogFootprintArgs: Decodable, Sendable {
  let title: String
}

private nonisolated struct CreateItemArgs: Decodable, Sendable {
  let title: String
  let kind: String
  let timeSpec: TimeSpec?
  let isDeadline: Bool?
  let nudgePrompt: String?

  enum CodingKeys: String, CodingKey {
    case title
    case kind
    case timeSpec = "time_spec"
    case isDeadline = "is_deadline"
    case nudgePrompt = "nudge_prompt"
  }
}

private nonisolated struct RescheduleItemArgs: Decodable, Sendable {
  let target: String
  let timeSpec: TimeSpec
  let isDeadline: Bool?
  let nudgePrompt: String?

  enum CodingKeys: String, CodingKey {
    case target
    case timeSpec = "time_spec"
    case isDeadline = "is_deadline"
    case nudgePrompt = "nudge_prompt"
  }
}

private nonisolated struct TargetOnlyArgs: Decodable, Sendable {
  let target: String
}

/// 只生成提案。所有工具均通过校验后，编排器才可提交整批变更。
@MainActor
enum NudgeKernel {
  struct Clarification: Error {
    let question: String
    init(_ question: String = "这次没有改动。能再说一下具体事项和要做的操作吗？") {
      self.question = question
    }
  }

  static func deadlineRequested(_ text: String) -> Bool {
    guard !["不是截止", "不用提前", "不要提前", "别提前"].contains(where: text.contains) else { return false }
    return text.range(
      of: #"(截止|截至|最迟|最晚|点半?之?前|分之?前|[0-9]{1,2}[:：][0-9]{2}之?前|deadline|ddl)"#,
      options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// 将一轮工具调用转换为待校验的提案，不修改数据库或通知。
  ///
  /// - Throws: 参数无效或目标有歧义时中止整批解析，调用方不得执行已解析的部分。
  static func propose(_ calls: [AIToolCallDTO], input: String, items: [NudgeItem], now: Date) throws
    -> NudgeTurnResponseDTO
  {
    var creations: [CreatedNudgeItemDTO] = []
    var updates: [NudgeItemUpdateDTO] = []
    guard Set(calls.map(\.id)).count == calls.count else { throw Clarification() }
    let decoder = JSONDecoder()
    func resolve(_ query: String) throws -> NudgeItem {
      let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
      let matches = items.filter {
        $0.status != .completed && $0.status != .cleared
          && ($0.id == UUID(uuidString: key) || $0.content == key)
      }
      guard matches.count == 1 else {
        let options = items.filter { $0.status == .active && $0.content.contains(key) }
          .prefix(4).map { "「\($0.content)」" }.joined(separator: "、")
        throw Clarification(
          options.isEmpty ? "你指的是哪件事？请告诉我完整名称。" : "你指的是\(options)中的哪一项？请说一下完整名称或时间。")
      }
      return matches[0]
    }
    func dates(_ spec: TimeSpec, _ deadline: Bool?, anchor: Date? = nil) throws -> (String, String)
    {
      guard
        case let .success(result) = DateResolver.resolve(
          spec: spec, isDeadline: deadline == true && deadlineRequested(input),
          baseDate: anchor, now: now)
      else {
        throw Clarification("这个时间没法确定。请告诉我具体哪天、几点，或从现在起多久后提醒？")
      }
      return (
        NudgeDateParser.formatLocalISO(result.targetDate),
        NudgeDateParser.formatLocalISO(result.reminderDate)
      )
    }
    for call in calls {
      let data = Data(call.argumentsJSON.utf8)
      switch call.name {
      case "log_footprint":
        let args = try decoder.decode(LogFootprintArgs.self, from: data)
        creations.append(.init(kind: .completedLog, content: args.title))
      case "create_item":
        let args = try decoder.decode(CreateItemArgs.self, from: data)
        guard ["action", "thought"].contains(args.kind),
          args.timeSpec == nil || args.kind == "action",
          args.isDeadline != true || args.timeSpec != nil
        else { throw Clarification() }
        let times = try args.timeSpec.map { try dates($0, args.isDeadline) }
        creations.append(
          .init(
            kind: times != nil ? .scheduledAction : args.kind == "thought" ? .thought : .openAction,
            content: args.title, targetTimeISO: times?.0, reminderTimeISO: times?.1,
            nudgePrompt: args.nudgePrompt))
      case "reschedule_item":
        let args = try decoder.decode(RescheduleItemArgs.self, from: data)
        let item = try resolve(args.target)
        let times = try dates(
          args.timeSpec, args.isDeadline, anchor: item.targetDate ?? item.reminderDate)
        updates.append(
          .init(
            itemID: item.id.uuidString, action: .reschedule,
            newTargetTimeISO: times.0, newReminderTimeISO: times.1, newNudgePrompt: args.nudgePrompt
          ))
      case "complete_item", "dismiss_item":
        let args = try decoder.decode(TargetOnlyArgs.self, from: data)
        let item = try resolve(args.target)
        updates.append(
          .init(
            itemID: item.id.uuidString, action: call.name == "complete_item" ? .complete : .dismiss)
        )
      default:
        throw Clarification()
      }
    }
    return .init(assistantReply: "", createdItems: creations, itemUpdates: updates)
  }
}
