import Foundation

/// 仅匹配单个、明确的本地提醒。时间和事项均来自原句，不使用模型猜出的字段。
nonisolated struct SimpleReminder {
  let title: String
  let date: Date
  let when: String

  init?(_ raw: String, now: Date = .now, calendar: Calendar = .current) {
    let text = raw.trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!")))
    guard let match = text.wholeMatch(of: #/^(?:请|帮我)?(.{1,24}?)(?:提醒我|叫我)(.{1,50})$/#) else {
      return nil
    }
    let time = match.1.trimmingCharacters(in: .whitespaces)
    let subject = match.2.trimmingCharacters(in: .whitespaces)
    let uncertain = [
      "不", "没", "别", "如果", "取消", "算了", "等会", "再说", "或者", "还是", "那个",
      "这件", "那件", "他", "她", "它", "待定", "可能", "应该", "先", "然后", "再提醒", "改成",
      "每天", "每周", "每月", "每年", "并且", "同时", "还有", "顺便", "以及", "改到", "明天", "今天",
      "后天", "分钟后", "小时后", "点半", "提醒我", "刚才", "上次", "一样", "具体", "什么", "一下就行",
    ]
    guard !subject.isEmpty, !uncertain.contains(where: subject.contains),
      subject.rangeOfCharacter(from: .punctuationCharacters) == nil,
      subject.range(
        of: #"(?:[0-9零一二两三四五六七八九十]+点|[0-9]+秒后|[或和与]|^一下$)"#, options: .regularExpression) == nil
    else { return nil }
    title = subject
    if let relative = time.wholeMatch(of: #/(?:再过|过)?(.+?)后/#),
      let duration = OfflineReplyResolver.parseDuration(String(relative.1)),
      duration.seconds >= 5, duration.seconds <= 604800
    {
      date = now.addingTimeInterval(duration.seconds)
      when = String(relative.1) + "后"
      return
    }
    guard
      let clock = time.wholeMatch(
        of:
          #/(今天|明天|后天|今|明)?(早上|上午|下午|晚上|早|晚|中午)?\s*([0-9一二两三四五六七八九十]+)(?:点(半|[0-9一二两三四五六七八九十]+分)?|[:：]([0-9]{2}))/#
      ),
      var hour = OfflineReplyResolver.number(String(clock.3)), (0...23).contains(hour)
    else { return nil }
    let day = String(clock.1 ?? "")
    let period = String(clock.2 ?? "")
    let offset = day.hasPrefix("明") ? 1 : day == "后天" ? 2 : 0
    switch period {
    case "早", "早上", "上午": guard (1...11).contains(hour) else { return nil }
    case "晚", "晚上", "下午":
      if (1...11).contains(hour) { hour += 12 }
      guard hour >= 13 else { return nil }
    case "中午":
      guard hour == 12 || hour == 1 else { return nil }
      if hour == 1 { hour = 13 }
    default:
      guard hour > 12 || hour == 0 || clock.5 != nil else { return nil }
    }
    var minute = 0
    if let m = clock.4 {
      if m == "半" {
        minute = 30
      } else if let value = OfflineReplyResolver.number(String(m.dropLast())) {
        minute = value
      } else {
        return nil
      }
    } else if let m = clock.5 {
      minute = Int(m) ?? -1
    }
    guard
      case let .success(schedule) = DateResolver.resolve(
        spec: .init(mode: "calendar", dayOffset: offset, hour: hour, minute: minute),
        now: now, calendar: calendar)
    else { return nil }
    date = schedule.reminderDate
    when = time
  }

  /// 只接受紧接上一条提醒的改口，不能改到另一个同名事项上。
  static func correction(_ text: String, title: String, now: Date = .now) -> SimpleReminder? {
    guard let edit = text.wholeMatch(of: #/(?:不对[，, ]*)?(?:改成|改为|改到|换成)(.+)/#) else { return nil }
    var time = String(edit.1)
    if time.hasSuffix(title) { time.removeLast(title.count) }
    if time.hasSuffix("提醒我") { time.removeLast(3) }
    return SimpleReminder(time + "提醒我" + title, now: now)
  }

  var proposal: NudgeTurnResponseDTO {
    let iso = NudgeDateParser.formatLocalISO(date)
    return .init(
      assistantReply: "",
      createdItems: [
        .init(
          kind: .scheduledAction, content: title, targetTimeISO: iso, reminderTimeISO: iso,
          nudgePrompt: "到时间啦，记得\(title)。")
      ])
  }
}
