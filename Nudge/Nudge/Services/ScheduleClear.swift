import Foundation
import SwiftData

/// 清除是本地可撤销操作，不允许模型把模糊范围扩展成全选。
@MainActor
struct ScheduleClear {
  struct Entry {
    let id: UUID
    let title: String
    let status: NudgeItemStatus
    let revision: Date
  }
  let restoring: Bool
  let entries: [Entry]
  let scope: String
  let created: Date
  var prompt: String {
    let names = entries.prefix(5).map { "「\($0.title)」" }.joined(separator: "、")
    if restoring { return "要恢复这\(entries.count)项吗？\n\(names)" }
    return
      "要移入回收站吗？\n\(scope)的 \(entries.count) 项\n\(names)\(entries.count > 5 ? "等" : "")\n聊天记录会保留。"
  }

  init(items: [NudgeItem], scope: String, now: Date = .now) {
    restoring = items.first?.status == .cleared
    self.scope = scope
    self.created = now
    self.entries = items.map {
      Entry(id: $0.id, title: $0.content, status: $0.status, revision: $0.updatedAt)
    }
  }

  static func parse(
    _ input: String, items: [NudgeItem], now: Date = .now,
    calendar: Calendar = .current
  ) throws -> ScheduleClear? {
    typealias Ask = NudgeKernel.Clarification
    let text = input.trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!")))
    let trash = items.filter { $0.status == .cleared && ($0.trashExpiresAt ?? .distantPast) > now }
      .sorted { $0.updatedAt > $1.updatedAt }
    if ["恢复刚才删掉的", "恢复刚才删除的", "恢复上一条", "恢复刚刚清除的"].contains(text),
      let first = trash.first
    {
      return .init(items: trash.filter { $0.updatedAt == first.updatedAt }, scope: "最近移入", now: now)
    }
    if let restore = text.wholeMatch(of: #/(?:请)?(?:帮我)?(?:从回收站)?(?:恢复|找回|还原)(?:回收站里?的?)?(.+)/#) {
      let name = restore.1.trimmingCharacters(
        in: .whitespaces.union(CharacterSet(charactersIn: "「」“”")))
      let matches =
        ["全部", "所有日程", "全部日程"].contains(name) ? trash : trash.filter { $0.content == name }
      if matches.isEmpty { throw Ask("回收站里没有找到对应日程。可以说“查看回收站”核对名称。") }
      guard matches.count == 1 || ["全部", "所有日程", "全部日程"].contains(name) else {
        throw Ask("回收站里有多条同名日程。请在设置的回收站里选择要恢复的那一条。")
      }
      return .init(items: matches, scope: "回收站", now: now)
    }
    if text.contains("回收站") || text.contains("刚才删") {
      guard !trash.isEmpty else { throw Ask("回收站是空的。") }
      let names = trash.prefix(10).map { "「\($0.content)」" }.joined(separator: "、")
      throw Ask("回收站有 \(trash.count) 项，最近移入的有\(names)。想找回哪一项？说“恢复”加完整名称就好。")
    }
    let verbs = ["清除", "清空", "清理", "删除", "删掉", "移除"]
    guard verbs.contains(where: text.contains) else { return nil }
    guard
      let command = text.wholeMatch(of: #/(?:请)?(?:帮我)?(?:把)?(?:清除|清空|清理|删除|删掉|移除)(.+)/#)
        ?? text.wholeMatch(of: #/(?:请)?(?:帮我)?把(.+?)(?:清除|清空|清理|删除|删掉|移除)/#),
      !["？", "?", "别", "不", "除了", "除外", "或者", "如果", "可能", "还是", "算了"].contains(where: text.contains)
    else { throw Ask("还没有清除。你要清除哪些日程？可以说完整名称、日期或“已完成”。") }
    var range = command.1.trimmingCharacters(
      in: .whitespaces.union(CharacterSet(charactersIn: "「」“”")))
    var candidates = items.filter { $0.status != .cleared && $0.status != .dismissed }
    let exact = candidates.filter { $0.content == range }
    if exact.count == 1 && !["已完成", "所有", "全部", "今天", "明天", "昨天"].contains(range) {
      return .init(items: exact, scope: "指定", now: now)
    }
    candidates.removeAll { $0.kind == .thought }
    let days = ["今天": 0, "明天": 1, "昨天": -1, "前天": -2, "后天": 2]
    var day: Date?
    if let key = days.keys.first(where: { range.hasPrefix($0) }) {
      day = calendar.date(byAdding: .day, value: days[key]!, to: now)
      range.removeFirst(key.count)
    } else if let date = range.prefixMatch(
      of: #/(?:([0-9]{4})[年\-\/])?([0-9]{1,2})[月\-\/]([0-9]{1,2})[日号]?/#)
    {
      let y = date.1.flatMap { Int($0) } ?? calendar.component(.year, from: now)
      let parts = DateComponents(year: y, month: Int(date.2), day: Int(date.3))
      guard let value = calendar.date(from: parts), calendar.date(value, matchesComponents: parts)
      else {
        throw Ask("这个日期不存在。你要清除哪一天的日程？")
      }
      day = value
      range.removeFirst(date.0.count)
    }
    func stripPrefix(_ choices: [String]) -> Bool {
      guard let prefix = choices.first(where: { range.hasPrefix($0) }) else { return false }
      range.removeFirst(prefix.count)
      range = range.trimmingCharacters(in: .whitespaces)
      return true
    }
    if day != nil { _ = stripPrefix(["的"]) }
    let all = stripPrefix(["全部", "所有"])
    let completed = stripPrefix(["已经完成", "已完成", "完成了", "完成的"])
    _ = stripPrefix(["的"])
    _ = stripPrefix(["所有", "全部"])
    let scopeWords = ["", "日程", "事项", "任务", "提醒", "待办", "记录", "足迹"]
    if completed { candidates = candidates.filter { $0.status == .completed } }
    if let day {
      candidates = candidates.filter { item in
        let date =
          completed ? item.completedAt : item.targetDate ?? item.reminderDate ?? item.completedAt
        return date.map { calendar.isDate($0, inSameDayAs: day) } ?? false
      }
    }
    var scope =
      day.map { $0.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))) }
      ?? ""
    if completed { scope += "已完成" }
    if scopeWords.contains(range) {
      guard completed || day != nil || (all && ["日程", "任务", "事项"].contains(range)) else {
        throw Ask("你要清除哪一项或哪天的日程？也可以说“清除已完成”。")
      }
      if range == "提醒" {
        candidates = candidates.filter { $0.status == .active && $0.reminderDate != nil }
      }
      if range == "待办" && !completed { candidates = candidates.filter(\.isActiveAction) }
      if range == "足迹" { candidates = candidates.filter { $0.status == .completed } }
      if scope.isEmpty { scope = "全部日程" }
    } else {
      let names = range.components(separatedBy: CharacterSet(charactersIn: "、,，"))
        .map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "「」“”"))) }
      var chosen: [NudgeItem] = []
      for name in names {
        let matches = candidates.filter { $0.content == name }
        guard matches.count == 1, !chosen.contains(where: { $0.id == matches[0].id }) else {
          let options = candidates.filter { $0.content.contains(name) }.prefix(4).map(\.content)
            .joined(separator: "、")
          throw Ask(options.isEmpty ? "没有找到唯一匹配的事项。能告诉我完整名称吗？" : "你要清除哪一项？\(options)。也可以加上日期。")
        }
        chosen.append(matches[0])
      }
      candidates = chosen
      if scope.isEmpty { scope = "指定" }
    }
    guard !candidates.isEmpty else { throw Ask("没有符合范围的日程，未作改动。") }
    return .init(items: candidates, scope: scope, now: now)
  }

  /// 写入前验证整批版本。恢复时不重建已经过时的通知。
  func apply(
    in context: ModelContext, notifications: any ReminderScheduling, source: ChatMessageSource,
    now: Date = .now
  ) throws -> UUID {
    let all = try context.fetch(FetchDescriptor<NudgeItem>())
    let index = Dictionary(grouping: all, by: \.id)
    guard !entries.isEmpty, now.timeIntervalSince(created) < 300,
      Set(entries.map(\.id)).count == entries.count
    else {
      throw NudgeKernel.Clarification("清除请求已经失效。请重新指定范围。")
    }
    let targets: [NudgeItem] = try entries.map { entry in
      guard let group = index[entry.id], group.count == 1, let item = group.first,
        item.status == entry.status, item.updatedAt == entry.revision,
        (item.status == .cleared) == restoring,
        !restoring || (item.trashExpiresAt ?? .distantPast) > now
      else {
        throw NudgeKernel.Clarification("事项已发生变化，未执行操作。请重新选择。")
      }
      return item
    }
    if context.hasChanges { try context.save() }
    guard let expiry = Calendar(identifier: .gregorian).date(byAdding: .month, value: 1, to: now)
    else {
      throw NudgeKernel.Clarification("无法计算回收站保留时间，未作改动。")
    }
    for item in targets {
      if restoring {
        item.status = item.statusBeforeTrash.flatMap(NudgeItemStatus.init(rawValue:)) ?? .active
        item.statusBeforeTrash = nil
        item.trashExpiresAt = nil
        if let date = item.reminderDate, date <= now { item.reminderDate = nil }
      } else {
        item.statusBeforeTrash = item.status.rawValue
        item.status = .cleared
        item.trashExpiresAt = expiry
      }
      item.updatedAt = now
    }
    let label = entries.count == 1 ? "「\(entries[0].title)」" : "\(entries.count) 项日程"
    let message = ChatMessage(
      role: .assistant, content: restoring ? "已恢复\(label)。" : "\(label)已移入回收站，保留一个月。",
      source: source)
    context.insert(message)
    do { try context.save() } catch {
      context.rollback()
      throw error
    }
    for item in targets {
      if !restoring {
        notifications.cancelReminder(for: item)
      } else if item.status == .active && item.reminderDate != nil {
        notifications.scheduleReminder(for: item)
      }
    }
    if context.hasChanges { try? context.save() }
    return message.id
  }

  /// 永久删除已到期的回收站记录，保留关联对话。
  ///
  /// - Returns: 本次成功删除的事项数量。
  @discardableResult
  static func purgeExpired(in context: ModelContext, now: Date = .now) throws -> Int {
    let expired = try context.fetch(FetchDescriptor<NudgeItem>()).filter {
      $0.status == .cleared && ($0.trashExpiresAt ?? .distantFuture) <= now
    }
    guard !expired.isEmpty else { return 0 }
    if context.hasChanges { try context.save() }
    for item in expired { context.delete(item) }
    do { try context.save() } catch {
      context.rollback()
      throw error
    }
    return expired.count
  }
}
