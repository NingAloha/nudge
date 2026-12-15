import Foundation

/// 保留“已完成 A，B 改到某天”里的明确分句，仅可并入下一轮可见的确认清单。
@MainActor
struct ClarificationDraft {
  private let completedID: UUID
  private let revision: Date
  private let expires: Date
  let question: String

  init?(_ input: String, items: [NudgeItem], now: Date = .now) {
    let clauses = input.components(separatedBy: CharacterSet(charactersIn: "，,；;。")).filter {
      !$0.isEmpty
    }
    guard clauses.count == 2,
      let clause = clauses[0].wholeMatch(of: #/^(.{2,40}?)(?:已完成|完成了|搞定了)$/#),
      ["推迟", "挪到", "改到", "改成", "延后"].contains(where: clauses[1].contains),
      !["不", "没", "别", "如果", "可能", "似乎", "？", "?"].contains(where: input.contains),
      TurnReview.unresolvedIntent(clauses[1], items: items) != nil
    else { return nil }
    let subject = String(clause.1)
    let candidates = items.filter { $0.isActiveAction && $0.content.hasSuffix(subject) }
    guard candidates.count == 1, let item = candidates.first else { return nil }
    completedID = item.id
    revision = item.updatedAt
    expires = now.addingTimeInterval(300)
    question = "「\(item.content)」先记作待确认完成。另一件事具体是哪一项，要改到哪天几点？我会等你确认后一起处理。"
  }

  func merge(_ dto: NudgeTurnResponseDTO, answer: String, items: [NudgeItem], now: Date = .now)
    -> NudgeTurnResponseDTO
  {
    guard now < expires,
      items.contains(where: {
        $0.id == completedID && $0.updatedAt == revision && $0.isActiveAction
      }),
      !["只", "别", "不", "没", "撤回", "算了", "保留"].contains(where: answer.contains),
      dto.createdItems.isEmpty, dto.itemUpdates.count == 1, let update = dto.itemUpdates.first,
      update.action == .reschedule, let id = UUID(uuidString: update.itemID), id != completedID,
      let target = items.first(where: { $0.id == id }),
      answer.contains(String(target.content.suffix(2)))
    else { return dto }
    return .init(
      assistantReply: dto.assistantReply,
      itemUpdates: [.init(itemID: completedID.uuidString, action: .complete), update])
  }
}
