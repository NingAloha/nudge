import Foundation
import SwiftData

extension TurnReview {
  /// 重新核对版本，保存日程与回复，再请求系统更新通知。
  ///
  /// 校验与保存之间不能引入挂起点。系统通知独立于数据库事务，后续由通知对账补齐。
  ///
  /// - Returns: 已保存的助手消息，供界面显示和关联撤销操作。
  func commit(
    in modelContext: ModelContext, notifications: any ReminderScheduling,
    source: ChatMessageSource, acknowledgement: String? = nil
  ) throws -> ChatMessage {
    let items = try modelContext.fetch(FetchDescriptor<NudgeItem>())
    guard isCurrent(in: items) else {
      throw NudgeKernel.Clarification("时间已过或事项已变化，这批操作没有执行。你现在想怎么安排？")
    }
    if modelContext.hasChanges { try modelContext.save() }
    let dto = proposal
    func reminderLabel(_ reminder: Date, target: Date?) -> String {
      let time = DateResolver.formatDisplayTime(reminder)
      guard let target, target > reminder else { return time }
      return time + "（" + DateResolver.leadDescription(target: target, reminder: reminder) + "）"
    }
    let assistantMessage = ChatMessage(
      role: .assistant, content: acknowledgement ?? "好，已处理。",
      source: source, deliveryState: .delivered)
    modelContext.insert(assistantMessage)
    var schedule: [NudgeItem] = []
    var cancel: [NudgeItem] = []
    var capsules: [ChatActionCapsule] = []

    // 1. 写入新拆解出的条目
    for created in dto.createdItems {
      let trimmedContent = created.content.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedContent.isEmpty else { continue }

      let targetDate = NudgeDateParser.parseISO(created.targetTimeISO)
      let reminderDate = NudgeDateParser.parseISO(created.reminderTimeISO)
      let newItem = NudgeItem(
        kind: created.kind,
        content: trimmedContent,
        rawExcerpt: created.rawExcerpt,
        targetDate: targetDate,
        reminderDate: reminderDate,
        nudgePrompt: created.nudgePrompt
      )
      modelContext.insert(newItem)
      // 先 insert 再关联反向关系，由 SwiftData 自动同步 assistantMessage.linkedItems
      newItem.originMessage = assistantMessage

      if newItem.status == .active, newItem.reminderDate != nil {
        schedule.append(newItem)
      }

      let createdKind: ChatActionCapsuleKind
      switch newItem.kind {
      case .completedLog: createdKind = .createdFootprint
      case .scheduledAction: createdKind = .createdReminder
      case .openAction: createdKind = .createdOpenAction
      case .thought: createdKind = .createdThought
      }
      capsules.append(
        ChatActionCapsule(
          itemID: newItem.id,
          actionKind: createdKind,
          title: newItem.content,
          timeText: (newItem.reminderDate ?? newItem.targetDate).map {
            reminderLabel($0, target: newItem.targetDate)
          }
        ))
    }

    // 2. 更新已有条目状态或时间
    var mutatedIDs: [UUID] = []
    for update in dto.itemUpdates {
      guard let uuid = UUID(uuidString: update.itemID),
        let item = items.first(where: { $0.id == uuid })
      else {
        modelContext.rollback()
        throw NudgeKernel.Clarification()
      }

      switch update.action {
      case .complete:
        item.markCompleted()
        cancel.append(item)
        capsules.append(
          ChatActionCapsule(
            itemID: item.id,
            actionKind: .completed,
            title: item.content
          ))

      case .reschedule:
        let reminder = NudgeDateParser.parseISO(update.newReminderTimeISO)
        item.reschedule(
          targetDate: NudgeDateParser.parseISO(update.newTargetTimeISO) ?? reminder,
          reminderDate: reminder, nudgePrompt: update.newNudgePrompt,
          isDeferral: item.status == .active)
        schedule.append(item)
        capsules.append(
          .init(
            itemID: item.id, actionKind: .rescheduled, title: item.content,
            timeText: reminder.map { reminderLabel($0, target: item.targetDate) }))
      case .deferItem:
        item.markDeferred()
        cancel.append(item)
        capsules.append(.init(itemID: item.id, actionKind: .deferred, title: item.content))

      case .dismiss:
        item.markDismissed()
        cancel.append(item)
        capsules.append(
          ChatActionCapsule(
            itemID: item.id,
            actionKind: .dismissed,
            title: item.content
          ))

      case .updateContent:
        if let updatedContent = update.updatedContent?.trimmingCharacters(
          in: .whitespacesAndNewlines),
          !updatedContent.isEmpty
        {
          item.content = updatedContent
          item.updatedAt = .now
          if item.reminderDate != nil {
            schedule.append(item)
          }
          capsules.append(
            ChatActionCapsule(
              itemID: item.id,
              actionKind: .updatedContent,
              title: item.content
            ))
        }
      }
      mutatedIDs.append(item.id)
    }

    assistantMessage.mutatedItemIDs = mutatedIDs
    assistantMessage.actionCapsules = capsules
    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    for item in cancel { notifications.cancelReminder(for: item) }
    for item in schedule { notifications.scheduleReminder(for: item) }
    if !schedule.isEmpty { try? modelContext.save() }
    return assistantMessage
  }
}
