import Foundation

/// 日期明确但用途或钟点缺失时，只保留本轮草稿，不创建零点通知。
struct DeadlineDraft {
  let title: String
  let day: Date
  let isDeadline: Bool
  let source: ChatMessageSource
  let expires: Date

  enum Result {
    case ask(DeadlineDraft, String)
    case save(TurnReview, String)
  }

  static func parse(
    _ input: String, previous: Self?, source: ChatMessageSource,
    items: [NudgeItem], now: Date = .now, calendar: Calendar = .current
  ) throws -> Result? {
    typealias Ask = NudgeKernel.Clarification
    let text = input.trimmingCharacters(in: CharacterSet(charactersIn: " 。！!"))
      .replacingOccurrences(of: "：", with: ":")
    let prior = previous.flatMap { $0.expires > now && $0.source == source ? $0 : nil }
    if let prior, ["ddl", "deadline", "截止", "截止时间"].contains(text.lowercased()) {
      let draft = Self(
        title: prior.title, day: prior.day, isDeadline: true, source: source, expires: prior.expires
      )
      return .ask(draft, "「\(prior.title)」当天几点截止？")
    }
    guard text.contains("号") || text.contains("日") || text.contains(":") else { return nil }
    // 日期、时间和截止标记必须覆盖整句，避免从条件句里截取出可执行片段。
    guard
      let match = text.wholeMatch(
        of:
          #/([^0-9，,。；;！？?\n]*?)\s*((?i:ddl|deadline)|截[止至](?:时间)?(?:为|是|到)?)?\s*(?:(?:([0-9]{1,2})月)?([0-9]{1,2})[日号])?\s*(?:([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?)?\s*((?i:ddl|deadline)|截[止至])?/#
      ),
      match.4 != nil || match.5 != nil
    else { return nil }

    let named = match.1.trimmingCharacters(in: .whitespaces)
    let marked = match.2 != nil || match.8 != nil
    guard match.4 != nil || (named.isEmpty && (marked || prior != nil)) else { return nil }
    if named.isEmpty && prior == nil {
      throw Ask("是哪件事的时间？请告诉我事项名称和日期。")
    }
    let title = named.isEmpty ? prior?.title ?? "" : named
    guard title.count >= 2, title.count <= 60,
      !title.contains(
        #/提醒|取消|修改|改到|改成|删除|完成|如果|假设|应该|好像|转述|他说|她说|是否|能否|请问|确认|多个|全部|所有|同时|另一个|另外|要是|的话|下个月|上个月|本月|月底|明年|今年|推后|延后|每周|每天|到期|[“”「」]|不|没|别|或|也许|可能|那个|这个|还有|和|、|截止|时间|提前|推迟|下月|上月|每月|[年月日号:]/#
      ),
      TurnReview.unresolvedIntent(title, items: items) == nil
    else { return nil }

    var components = calendar.dateComponents(
      [.year, .month, .day], from: title == prior?.title ? prior?.day ?? now : now)
    if let number = match.4 {
      components.day = Int(number)
      if let month = match.3 {
        components.month = Int(month)
        if calendar.component(.month, from: now) == 12 && components.month == 1 {
          components.year = calendar.component(.year, from: now) + 1
        }
      }
    }
    guard let day = calendar.date(from: components),
      calendar.date(day, matchesComponents: components),
      day >= calendar.startOfDay(for: now)
    else { throw Ask("日期无效或已过。具体是哪月哪日？") }
    if named.isEmpty, let prior, day != prior.day {
      throw Ask("日期和刚才不同。请把事项名称和新的截止时间一起告诉我。")
    }
    let deadline =
      marked || (title == prior?.title && day == prior?.day && prior?.isDeadline == true)
    let draft = Self(
      title: title, day: day, isDeadline: deadline, source: source,
      expires: now.addingTimeInterval(300))
    let label = "\(calendar.component(.month, from: day))月\(calendar.component(.day, from: day))日"
    guard let hour = match.5, let minute = match.6 else {
      let question =
        deadline ? "「\(title)」\(label)几点截止？" : "「\(title)」\(label)是截止日期，还是想当天收到提醒？具体几点？"
      return .ask(draft, question)
    }
    guard deadline else { return nil }
    components.hour = Int(hour)
    components.minute = Int(minute)
    components.second = match.7.flatMap { Int($0) } ?? 0
    guard let target = calendar.date(from: components),
      calendar.date(target, matchesComponents: components),
      target > now
    else { return .ask(draft, "这个时间无效或已过。\(label)几点截止？") }
    guard !items.contains(where: { $0.isActiveAction && $0.content == title }) else {
      throw Ask("已经有「\(title)」了。要修改原来的截止时间，还是另记一条？")
    }
    let reminder = DateResolver.deadlineReminder(for: target, now: now)
    let dto = NudgeTurnResponseDTO(
      assistantReply: "",
      createdItems: [
        .init(
          kind: .scheduledAction, content: title,
          targetTimeISO: NudgeDateParser.formatLocalISO(target),
          reminderTimeISO: NudgeDateParser.formatLocalISO(reminder))
      ])
    let review = try TurnReview.check(dto, input: title + "截止", items: items, now: now)
    return .save(
      review,
      "已记下「\(title)」，"
        + DateResolver.deadlineDescription(target: target, reminder: reminder, now: now) + "。")
  }
}
