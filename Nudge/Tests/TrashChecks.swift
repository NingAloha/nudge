import Foundation
import SwiftData

@MainActor
enum TrashChecks {
  static func run(_ trial: AgentTrials, client: OpenAIClient) async throws {
    let agent = trial.agent(client)
    let a = trial.first
    let b = trial.second
    let context = trial.store.mainContext
    let future = Calendar.current.date(byAdding: .day, value: 1, to: Date.now)!
    a.reschedule(targetDate: future, reminderDate: future)
    let log = NudgeItem(kind: .completedLog, content: "跑步")
    context.insert(log)
    b.markCompleted()
    try context.save()
    await agent.sendMessage("清除已完成")
    precondition(agent.confirmationMessageID != nil && log.isFootprint() && b.status == .completed)
    await agent.sendMessage("先不改")
    precondition(b.status == .completed)
    await agent.sendMessage("清理今天已完成的日程")
    await agent.sendMessage("确认")
    precondition(
      b.status == .cleared && !log.isFootprint() && log.status == .cleared && a.status == .active)
    await agent.sendMessage("查看回收站")
    let listing = try trial.lastReply()!
    precondition(listing.content.contains("跑步") && listing.content.contains(b.content))
    await agent.sendMessage("恢复跑步")
    precondition(log.status == .completed && log.isFootprint())
    agent.toggleTrash(b)
    precondition(b.status == .completed)
    await agent.sendMessage("清除明天的日程")
    precondition(a.status == .cleared && a.trashExpiresAt != nil)
    await agent.sendMessage("撤销")
    precondition(a.status == .active && a.reminderDate == future)
    await agent.sendMessage("删除交数学报告")
    precondition(a.status == .cleared)
    let fresh = ModelContext(trial.store)
    let stored = try fresh.fetch(FetchDescriptor<NudgeItem>())
    precondition(
      stored.contains { $0.id == a.id && $0.status == .cleared && $0.statusBeforeTrash == "active" }
    )
    await agent.sendMessage("从回收站恢复交数学报告")
    precondition(a.status == .active && a.reminderDate == future)
    let twin = NudgeItem(kind: .openAction, content: a.content)
    context.insert(twin)
    try context.save()
    for input in ["别清除所有日程", "删除交数学报告", "清除2026年2月30日的日程", "删除交实验报告、找不到的任务", "清空回收站"] {
      await agent.sendMessage(input)
      precondition(
        a.status == .active && b.status == .completed && twin.status == .active
          && log.isFootprint(), input)
    }
    let jan = Calendar(identifier: .gregorian).date(
      from: DateComponents(year: 2028, month: 1, day: 31, hour: 11))!
    let feb = Calendar(identifier: .gregorian).date(
      from: DateComponents(year: 2028, month: 2, day: 29, hour: 11))!
    let batch = ScheduleClear(items: [a, b], scope: "过期测试", now: jan)
    _ = try batch.apply(in: context, notifications: trial, source: .chat, now: jan)
    precondition(a.trashExpiresAt == feb)
    let early = try ScheduleClear.purgeExpired(in: context, now: feb.addingTimeInterval(-1))
    precondition(early == 0)
    do {
      _ = try ScheduleClear(items: [a], scope: "过期", now: feb).apply(
        in: context, notifications: trial, source: .chat, now: feb)
      fatalError("Expired item was restored")
    } catch is NudgeKernel.Clarification {}
    let removed = try ScheduleClear.purgeExpired(in: context, now: feb)
    let remaining = try context.fetchCount(FetchDescriptor<NudgeItem>())
    precondition(
      removed == 2 && remaining == 2 && log.status == .completed && twin.status == .active)
    print("Trash scope, undo, restore, expiry and isolation passed")
  }
}
