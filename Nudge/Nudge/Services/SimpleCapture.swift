import Foundation
import SwiftData

/// 处理明确授权的单条活动记录或无日期待办。
@MainActor
enum SimpleCapture {
  /// 只有同时说明已做完和要求记录，才把常见离合动词还原成活动名称。
  static func completedActivity(_ input: String, in context: ModelContext) throws -> TurnReview? {
    guard
      let match = input.wholeMatch(
        of: #/我?刚刚?(跑完步|散完步|游完泳|骑完车|跳完绳|锻炼完|运动完|冥想完)了?[，, ]*(?:帮我)?记(?:一?下|下来)[。！!]?/#)
    else { return nil }
    let name = match.1.replacingOccurrences(of: "完", with: "")
    let proposal = NudgeTurnResponseDTO(
      assistantReply: "", createdItems: [.init(kind: .completedLog, content: name)])
    return try TurnReview.check(
      proposal, input: "记录已完成" + name,
      items: context.fetch(FetchDescriptor<NudgeItem>()))
  }

  private static func isSchedulingAside(_ clause: String) -> Bool {
    clause.wholeMatch(of: #/(?:我)?(?:还|暂时|目前)?(?:没|没有)(?:具体|明确)?的?(?:规划|计划|时间|排期)/#) != nil
      || clause.wholeMatch(of: #/(?:时间|排期|计划|日期)(?:还没定|待定|没想好|不确定)/#) != nil
      || clause.wholeMatch(
        of: #/(?:时间|排期|日期)?(?:后面|以后|之后|回头|晚点|稍后)再?(?:排期|安排|定)|(?:时间|排期|日期)(?:后面|以后|之后|回头|晚点|稍后)再说/#)
        != nil
      || clause.wholeMatch(of: #/(?:暂时|先)?(?:不用|不|别)(?:提醒|排期|安排时间)/#) != nil
  }

  /// 只从上一条用户原话取标题。助手的提问只能作为上下文线索，不能提供待办内容。
  private static func previousTopic(for message: ChatMessage, in context: ModelContext) throws
    -> String?
  {
    var query = FetchDescriptor<ChatMessage>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
    query.fetchLimit = 3
    let recent = try context.fetch(query)
    guard recent.count == 3, recent.first?.id == message.id,
      recent[1].role == .assistant, recent[2].role == .user,
      recent[1].actionCapsules.isEmpty, recent[1].content.contains(#/[？?]/#),
      recent.allSatisfy({ $0.source == message.source && $0.deliveryState == .delivered }),
      message.createdAt.timeIntervalSince(recent[2].createdAt) < 300,
      recent[1].content.contains(#/(?:记成|记为|加到|记作|记入|列为)待办|(?:帮你|要我)记(?:下|一下)/#)
    else { return nil }
    let text = recent[2].content.trimmingCharacters(in: CharacterSet(charactersIn: " 。！!"))
    guard
      let plan = text.wholeMatch(of: #/((?:我们|我|团队|项目组|小组)?)(?:现在|最近|接下来)?(?:准备|打算|计划|想要|要)(.+)/#)
    else { return nil }
    let owner = ["我", "我们"].contains(plan.1) ? "" : String(plan.1)
    return owner + plan.2
  }

  static func review(for message: ChatMessage, in context: ModelContext) throws -> TurnReview? {
    let text = message.content.trimmingCharacters(in: CharacterSet(charactersIn: " 。！!"))
    guard text.contains("记"), !text.contains(where: \.isNewline) else { return nil }
    let clauses = text.components(separatedBy: CharacterSet(charactersIn: "，,；;。"))
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !isSchedulingAside($0) }
    guard clauses.count == 1,
      let command = clauses[0].wholeMatch(
        of: #/(?:请)?(?:先|帮我|给我|就|只){0,2}记(?:一下|下|成待办|为待办|个待办)[：: ]*(.*?)吧?/#)
    else { return nil }

    var name = String(command.1)
    let continuing = name.isEmpty
    if continuing {
      guard let topic = try previousTopic(for: message, in: context) else {
        throw NudgeKernel.Clarification("想先记下哪件事？说个待办名称就行。")
      }
      name = topic
    }
    guard name.count >= 2, name.count <= 100,
      !name.contains(
        #/[，,。；;？?！!、：“”「」]|或者|还是|如果|可能|再说|不|没|别|取消|完成|提醒|排期|安排时间|改到|截止|今天|明天|后天|今晚|明早|周[一二三四五六日天]|[0-9]+[年月日号]|点钟|\d[:：]|[一二两三四五六七八九十0-9]点|这个|那个|这件|那件|刚才|上面|然后|以及|还有|和|吗|呢/#
      ),
      !name.contains(#/(?:一个|一份|一下|什么|待办|这事|那事|它)$/#)
    else {
      if continuing { throw NudgeKernel.Clarification("想先记下哪一件事？请告诉我具体名称。") }
      return nil
    }

    let items = try context.fetch(FetchDescriptor<NudgeItem>())
    guard TurnReview.unresolvedIntent(name, items: items) == nil else { return nil }
    let key = duplicateKey(name)
    if items.contains(where: { $0.status == .active && duplicateKey($0.content) == key }) {
      throw NudgeKernel.Clarification("已有相似待办，暂未重复记录。想另记一条的话，请给它一个不同的名称。")
    }
    let proposal = NudgeTurnResponseDTO(
      assistantReply: "", createdItems: [.init(kind: .openAction, content: name)])
    return try TurnReview.check(proposal, input: "记下" + name, items: items)
  }

  private static func duplicateKey(_ name: String) -> String {
    name.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of: "一个", with: "")
      .replacingOccurrences(of: "的", with: "")
  }
}
