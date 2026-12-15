import Foundation
import SwiftData

/// 只接收用户提供的原定时间。补录不经过未来提醒调度，也不从助手的猜测中取值。
struct OverdueDraft {
  struct Reference {
    let id: UUID
    let revision: Date
    let title: String
    let source: ChatMessageSource

    init(_ item: NudgeItem, source: ChatMessageSource) {
      id = item.id
      revision = item.updatedAt
      title = item.content
      self.source = source
    }
  }

  let source: ChatMessageSource
  let original: Reference?
  private let expiry: Date
  private var day: Date?
  private var title: String?
  private var hour: Int?
  private var minute = 0
  private var ambiguous = false

  init(source: ChatMessageSource, original: Reference? = nil, now: Date = .now) {
    self.source = source
    self.original = original
    title = original?.title
    expiry = now.addingTimeInterval(300)
  }

  /// 返回仍缺少的条件，或在本轮得到完整的过去时间。无效补充不能变成新标题。
  mutating func read(_ input: String, now: Date = .now, calendar: Calendar = .current) throws
    -> Date?
  {
    typealias Ask = NudgeKernel.Clarification
    guard now < expiry else { throw Ask("上次补录已过期。请重新告诉我事项和原定时间。") }
    var text = input.trimmingCharacters(in: CharacterSet(charactersIn: "？?。！! "))
    if text.wholeMatch(of: #/确认(?:执行)?|就记这个就行了?|就这个|没完成啊?[，, ]*是逾期了/#) != nil { return nil }
    guard
      !text.contains(
        #/取消|删除|清空|改到|改成|提醒|不确定|别|不要|不用|或|还是|完成|明天|后天|可能|算了|不对|假如|如果|不是|不记|没逾期|未逾期|没有逾期|不逾期/#)
    else { throw Ask("没有改动。要补记逾期待办，请单独说明事项和原定时间。") }
    text = text.replacing(#/^(?:请)?(?:帮我)?(?:补记|记下|记录|记一下)(?:一条)?/#, with: "")
      .replacing(#/[，, ]*(?:你)?(?:帮我)?(?:补记|记下|记录|记一下)$/#, with: "")
      .replacing(#/[，, ]*(?:已经|已)?逾期了?的?(?:一件事|一条待办)?[，, ]*/#, with: "")
      .trimmingCharacters(in: .whitespaces)
    if let match = text.prefixMatch(of: #/^(昨天|前天|今天)\s*/#) {
      let offset = match.1 == "昨天" ? -1 : match.1 == "前天" ? -2 : 0
      day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))
      text.removeSubrange(match.range)
    } else if let match = text.prefixMatch(
      of: #/^(?:([0-9]{4})年)?([0-9]{1,2})月([0-9]{1,2})[日号]\s*/#)
    {
      let parts = DateComponents(
        year: match.1.flatMap { Int($0) } ?? calendar.component(.year, from: now),
        month: Int(match.2), day: Int(match.3))
      guard let date = calendar.date(from: parts), calendar.date(date, matchesComponents: parts)
      else { throw Ask("原定日期无效，请重新说明日期、时间和事项。") }
      day = date
      text.removeSubrange(match.range)
    }
    let period = text.prefixMatch(of: #/^(上午|早上|晚上|下午|凌晨)\s*/#)
    if let period { text.removeSubrange(period.range) }
    if let match = text.prefixMatch(
      of: #/^([0-9一二两三四五六七八九十]{1,3})(?:点(半|[0-9]{1,2}分)?|[:：]([0-9]{2}))\s*/#)
    {
      guard let value = OfflineReplyResolver.number(String(match.1)), (0...23).contains(value)
      else { throw Ask("原定时间无效，请用 24 小时制重新补录。") }
      hour = value
      minute =
        match.2 == "半" ? 30 : Int((match.2 ?? match.3 ?? "0").prefix(while: { $0.isNumber })) ?? 0
      ambiguous = (1...12).contains(value) && !(match.3 != nil && match.1.count == 2)
      text.removeSubrange(match.range)
    }
    if let period {
      guard let value = hour, (1...12).contains(value), value != 12 else {
        throw Ask("请用 24 小时制说明原定时间和事项。")
      }
      guard ambiguous, period.1 != "晚上" || value >= 6 else {
        throw Ask("时间有歧义，请用 24 小时制重新补录。")
      }
      hour = value + (["下午", "晚上"].contains(String(period.1)) ? 12 : 0)
      ambiguous = false
    }
    if !text.isEmpty {
      guard title == nil, text.count <= 80,
        !text.contains(#/[，,。？！、:：点分时号年月日\n]|昨天|今天|前天|记这个|那个|什么|哪|和|再|没|不|未|取消|逾期/#),
        text.first?.isNumber == false, !input.contains("?") && !input.contains("？")
      else { throw Ask("没有改动。请用「补记昨天 20:00 开组会，逾期了」这样的格式说明。") }
      title = text
    }
    guard minute < 60 else { throw Ask("分钟数无效，请重新说明原定时间和事项。") }
    guard let day, let hour, !ambiguous, title != nil else { return nil }
    var parts = calendar.dateComponents([.year, .month, .day], from: day)
    parts.hour = hour
    parts.minute = minute
    guard let target = calendar.date(from: parts), calendar.date(target, matchesComponents: parts),
      target < now
    else { throw Ask("原定时间需要是已经过去的有效时间。请重新说明日期、时间和事项。") }
    return target
  }

  var question: String {
    let date =
      day.map { $0.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))) } ?? ""
    guard let title else { return "\(date)逾期的是哪件事？请告诉我名称和原定时间。" }
    if ambiguous, let hour, hour != 12 {
      let time = minute == 0 ? "\(hour)点" : "\(hour)点\(minute)分"
      let later = hour >= 6 ? "晚上" : "下午"
      return "\(date)「\(title)」是上午\(time)还是\(later)\(time)？"
    }
    if ambiguous { return "「\(title)」是中午 12:00 还是凌晨 00:00？请用 24 小时制告诉我。" }
    return "「\(title)」原定\(day == nil ? "哪天" : date)几点？请用 24 小时制告诉我。"
  }

  /// 修改误记时保留原 ID。再次核对状态，避免覆盖其他窗口的修改。
  func save(_ target: Date, in context: ModelContext) throws -> (ChatMessage, NudgeItem) {
    typealias Ask = NudgeKernel.Clarification
    guard let title, target < .now, expiry > .now else { throw Ask() }
    let items = try context.fetch(FetchDescriptor<NudgeItem>())
    guard !items.contains(where: { $0.isActiveAction && $0.content == title }) else {
      throw Ask("待办中已有「\(title)」，没有重复添加。")
    }
    let message = ChatMessage(
      role: .assistant,
      content: "「\(title)」已记为逾期待办，原定 " + DateResolver.formatDisplayTime(target) + "。没有另设提醒。",
      source: source, deliveryState: .delivered)
    let item: NudgeItem
    if let original {
      let matches = items.filter { $0.id == original.id }
      guard matches.count == 1, let existing = matches.first,
        existing.updatedAt == original.revision,
        existing.content == title, existing.status == .completed, existing.kind == .completedLog
      else { throw Ask("原记录已改变，请在完成列表中重新选择。") }
      item = existing
      item.kind = .scheduledAction
      item.undoCompletion()
      item.targetDate = target
      item.reminderDate = nil
      message.mutatedItemIDs = [item.id]
    } else {
      item = NudgeItem(
        kind: .scheduledAction, content: title, targetDate: target, originMessage: message)
      context.insert(item)
    }
    message.actionCapsules = [
      .init(
        itemID: item.id, actionKind: original == nil ? .createdOpenAction : .reactivated,
        title: title)
    ]
    context.insert(message)
    do { try context.save() } catch {
      context.rollback()
      throw error
    }
    return (message, item)
  }
}
