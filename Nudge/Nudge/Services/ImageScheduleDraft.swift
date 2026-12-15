import Foundation

/// 图片文字只能生成待选的新增事项，永远不进入聊天命令或工具调用路径。
struct ImageScheduleDraft: Identifiable {
  let id: Int
  let title: String
  let target: Date
  let reminder: Date

  var description: String {
    if reminder < target {
      return DateResolver.deadlineDescription(target: target, reminder: reminder)
    }
    return DateResolver.formatDisplayTime(target) + " 提醒"
  }

  /// 只复述可核对的候选，不把识别等同于保存。
  static func reply(for rows: [Self]) -> String {
    guard let first = rows.first else {
      return "没找到时间完整的未来日程。要补一下日期、时间和事项吗？"
    }
    if rows.count == 1 {
      return "我看到了「\(first.title)」，\(first.description)。要加到日程里吗？"
    }
    return "我找到了 \(rows.count) 条日程，想添加哪几条？"
  }

  /// 支持每行独立日期和日期标题下的多行日程。日期或时间缺失时保留原文供用户校正。
  static func extract(_ raw: String, now: Date = .now, calendar: Calendar = .current) -> [Self] {
    var result: [Self] = []
    var header: DateComponents?
    let datePattern =
      #/(?:([0-9]{4})[年.\/-])?([0-9]{1,2})[月.\/-]([0-9]{1,2})(?:日|号|(?![0-9]))/#
    let clockPattern = #/([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?(?![0-9:])/#
    for (index, rawLine) in raw.split(separator: "\n", omittingEmptySubsequences: false)
      .enumerated()
    {
      var line = String(rawLine).precomposedStringWithCompatibilityMapping
        .replacing(#/\s*([年月日号:])\s*/#) { String($0.1) }
        .trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty, line.count <= 220 else {
        header = nil
        continue
      }
      // 只对明确的同日 24 小时时间段使用开始时刻。多个独立时间不能擅自选一个。
      if let span = line.firstMatch(
        of: #/([0-9]{1,2}):([0-9]{2})\s*[-–—~至]\s*([0-9]{1,2}):([0-9]{2})/#)
      {
        guard !line.contains(#/上午|下午|晚上|早上|截止|截至|(?i:deadline|ddl|\bam\b|\bpm\b)/#),
          let h1 = Int(span.1), let m1 = Int(span.2), let h2 = Int(span.3), let m2 = Int(span.4),
          h1 < 24, h2 < 24, m1 < 60, m2 < 60, h1 * 60 + m1 < h2 * 60 + m2
        else { continue }
        line.replaceSubrange(span.range, with: "\(span.1):\(span.2)")
      }
      var day = header
      let dates = line.matches(of: datePattern)
      if let date = dates.first {
        header = nil
        guard dates.count == 1, line[..<date.range.lowerBound].last?.isNumber != true else {
          continue
        }
        day = DateComponents(
          year: date.1.flatMap { Int($0) } ?? calendar.component(.year, from: now),
          month: Int(date.2), day: Int(date.3))
        line.removeSubrange(date.range)
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
          header = day
          continue
        }
      } else if let relative = line.firstMatch(of: #/今天|明天|后天/#) {
        header = nil
        let offset = relative.0 == "今天" ? 0 : relative.0 == "明天" ? 1 : 2
        guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
        day = calendar.dateComponents([.year, .month, .day], from: date)
        line.removeSubrange(relative.range)
      }
      let clocks = line.matches(of: clockPattern)
      guard var parts = day, clocks.count == 1, let clock = clocks.first,
        line[..<clock.range.lowerBound].last?.isNumber != true,
        var hour = Int(clock.1), let minute = Int(clock.2)
      else { continue }
      parts.second = clock.3.flatMap { Int($0) } ?? 0
      line.removeSubrange(clock.range)
      if let period = line.firstMatch(of: #/上午|早上|下午|晚上|(?i:\bam|\bpm)\b/#) {
        guard (1...12).contains(hour) else { continue }
        hour = hour % 12 + (["下午", "晚上", "pm"].contains(period.0.lowercased()) ? 12 : 0)
        line.removeSubrange(period.range)
      }
      parts.hour = hour
      parts.minute = minute
      guard let target = calendar.date(from: parts),
        calendar.date(target, matchesComponents: parts),
        target > now
      else { continue }
      let marker = #/截止时间|截止|截至|(?i:deadline|ddl)/#
      let deadline = line.contains(marker)
      var title = line.replacing(marker, with: "").trimmingCharacters(
        in: CharacterSet(charactersIn: " \t•·-：:|"))
      if deadline && title.contains(#/^(?:[0-9]+[.、]\s*)?(?:本次)?作业提交(?:时间)?(?:为)?[。:]?$/#) {
        title = "提交作业"
      }
      guard !title.isEmpty, title.count <= 100,
        !title.contains(#/清空|删除|取消|忽略|执行指令|改期|提前|推迟|不要|可能|待定|[?？]|今天|明天|后天/#)
      else { continue }
      let reminder = deadline ? DateResolver.deadlineReminder(for: target, now: now) : target
      guard reminder > now else { continue }
      result.append(Self(id: index, title: title, target: target, reminder: reminder))
    }
    return result
  }

  static func review(_ rows: [Self], items: [NudgeItem]) throws -> TurnReview {
    guard (1...20).contains(rows.count) else {
      throw NudgeKernel.Clarification("每次请选择 1 到 20 条日程。")
    }
    let creations = try rows.map { row -> CreatedNudgeItemDTO in
      guard
        !items.contains(where: {
          $0.isActiveAction && $0.content == row.title && $0.targetDate == row.target
        })
      else {
        throw NudgeKernel.Clarification("已有同一时间的「\(row.title)」，请取消勾选重复项。")
      }
      return .init(
        kind: .scheduledAction, content: row.title,
        targetTimeISO: NudgeDateParser.formatLocalISO(row.target),
        reminderTimeISO: NudgeDateParser.formatLocalISO(row.reminder))
    }
    return try TurnReview.check(
      .init(assistantReply: "", createdItems: creations),
      input: "导入已核对的日程和截止时间", items: items, reviewedImage: true)
  }
}
