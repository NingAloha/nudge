import Foundation

/// 只接收完整的查询句，不从修改或清理指令里截取关键词。
enum ScheduleQuery {
  case today, yesterday, history, pending, pendingToday, overdue

  init?(_ input: String) {
    let text = input.trimmingCharacters(in: CharacterSet(charactersIn: "？?。！!啊呀呢吗 "))
      .replacing(#/\s+/#, with: "")
    if text.wholeMatch(
      of:
        #/那?(?:看看|查看|显示|列出|帮我看看)?(?:我|我的)?(?:还有|有)?(?:哪些|什么|啥|多少)?(?:事项|任务|待办|日程)?(?:已经|已)?逾期(?:了|的)?(?:事项|任务|待办|日程)?(?:有哪些|有啥|有什么)?/#
    ) != nil {
      self = .overdue
    } else if let match = text.wholeMatch(
      of:
        #/(?:帮我看看|看看|查看|查一下)?我?(今天|今日|昨天|昨日)?我?都?(?:已经|已)?(?:完成了?|干了|做完了?|做了|搞定了?)(?:些)?(?:啥|什么|哪些|多少)(?:事|事情|任务|事项|待办|日程|项)?/#
    ) {
      self = ["昨天", "昨日"].contains(String(match.1 ?? "")) ? .yesterday : .today
    } else if text.wholeMatch(of: #/(?:查看|看看|显示)?(?:我的)?(?:历史完成|历史已完成|以往完成|完成历史)(?:记录|事项)?/#) != nil
    {
      self = .history
    } else if text.wholeMatch(of: #/(?:查看|看看|显示)?(?:我的)?(?:今日|今天)(?:已)?完成(?:记录|事项)?/#) != nil {
      self = .today
    } else if let match = text.wholeMatch(
      of:
        #/我?(今天|今日)?我?(?:还)?(?:有|剩下了?|剩)(?:什么|哪些|啥|多少)(?:事|事情|任务|事项|待办|日程)?(?:还)?(?:没干|没做完|没做|没完成|未完成|要做|要干)?的?/#
    ) {
      guard text.contains(#/没干|没做|没完成|未完成|要做|要干|待办|任务|日程|事项|事/#) else { return nil }
      self = match.1 == nil ? .pending : .pendingToday
    } else if text.wholeMatch(of: #/(?:查看|看看|显示)?(?:我的)?待办(?:列表|事项)?/#) != nil {
      self = .pending
    } else {
      return nil
    }
  }

  func answer(_ items: [NudgeItem], now: Date = .now, calendar: Calendar = .current) -> String {
    let overview = ScheduleOverview(items, now: now, calendar: calendar)
    switch self {
    case .today: return recap("今天", overview.today)
    case .yesterday:
      guard let day = calendar.date(byAdding: .day, value: -1, to: now) else { return "无法计算昨天的日期。" }
      return recap("昨天", items.filter { $0.isFootprint(on: day, calendar: calendar) })
    case .history:
      let days = overview.history
      guard !days.isEmpty else { return "今天之前还没有完成记录。" }
      let lines = days.prefix(7).map {
        recap(
          $0.id.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))),
          $0.items)
      }
      return lines.joined(separator: "\n") + (days.count > 7 ? "\n更早的记录可在顶部「历史完成」查看。" : "")
    case .pending, .pendingToday, .overdue:
      let entries = overview.pending.filter { item in
        if self == .overdue { return item.isOverdue(at: now) }
        guard self == .pendingToday else { return true }
        return [item.targetDate, item.reminderDate].compactMap { $0 }.contains {
          calendar.isDate($0, inSameDayAs: now)
        }
      }
      let prefix = self == .pendingToday ? "今天" : "目前"
      let kind = self == .overdue ? "逾期待办" : "待办"
      guard !entries.isEmpty else { return prefix + "没有" + kind + "。" }
      let lines = entries.prefix(20).map { item in
        guard let date = item.targetDate ?? item.reminderDate else { return "· " + item.content }
        if item.isOverdue(at: now) {
          return "· " + item.content + "  已逾期，原定 "
            + DateResolver.formatDisplayTime(date, now: now, calendar: calendar)
        }
        let deadline = item.reminderDate.map { $0 < date } == true
        return "· " + item.content + "  "
          + DateResolver.formatDisplayTime(date, now: now, calendar: calendar)
          + (deadline ? " 截止" : "")
      }
      return prefix + "还有 \(entries.count) 项\(kind)。\n" + lines.joined(separator: "\n")
        + (entries.count > 20 ? "\n其余请在顶部「待办」查看。" : "")
    }
  }

  private func recap(_ label: String, _ entries: [NudgeItem]) -> String {
    guard !entries.isEmpty else { return label + "还没有完成记录。" }
    var names: [String] = []
    var counts: [String: Int] = [:]
    for item in entries {
      if counts[item.content] == nil { names.append(item.content) }
      counts[item.content, default: 0] += 1
    }
    let summary = names.map { name in
      let n = counts[name, default: 1]
      return n == 1 ? name : "\(name) \(n) 次"
    }
    return "\(label)完成了 \(entries.count) 项，" + summary.joined(separator: "、") + "。"
  }
}
