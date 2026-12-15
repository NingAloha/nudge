import Foundation
import Observation
import SwiftData

/// 提供本轮请求的配置快照，允许测试注入虚构配置。
@MainActor
protocol AgentSettings {
  var isConfigured: Bool { get }
  var imageConfiguration: AIClientConfiguration? { get }
  func makeClientConfiguration(timeoutInterval: TimeInterval) -> AIClientConfiguration
}

/// 隔离系统通知副作用。回归测试使用计数替身，避免向真实设备推送。
@MainActor
protocol ReminderScheduling {
  func scheduleReminder(for item: NudgeItem)
  func cancelReminder(for item: NudgeItem)
  func removeAllReminders()
  func syncPendingNotifications(fetchActiveReminderItems: @MainActor () -> [NudgeItem]) async
    -> Bool
}

/// 串联聊天、通知回复和手动操作，管理当前可确认或撤销的变更。
///
/// 模型提案经 `TurnReview` 校验后才能提交。回收站和清空对话使用独立的本地流程。
@MainActor
@Observable
final class NudgeOrchestrator {
  private let modelContext: ModelContext
  private let settingsStore: any AgentSettings
  private let openAIClient: OpenAIClient
  private let notificationManager: any ReminderScheduling
  #if DEBUG
    private(set) var testRoute = "rejected"
  #endif
  private var lastCreation: (messageID: UUID, itemID: UUID, revision: Date)?
  private var lastClear: (messageID: UUID, restore: ScheduleClear)?
  var undoMessageID: UUID? { lastCreation?.messageID ?? lastClear?.messageID }
  private var clarification: ClarificationDraft?
  private(set) var confirmationMessageID: UUID?
  private enum Pending {
    case changes(TurnReview)
    case trash(ScheduleClear)
    case clearChat(expiry: Date)
    case date(DeadlineDraft)
    case overdue(OverdueDraft)
    case footprint(OverdueDraft.Reference)
  }
  private var pending: Pending? {
    didSet { if pending == nil { confirmationMessageID = nil } }
  }
  // MainActor 在 await 期间允许其他操作进入。新指令或清空数据会使旧请求失效，
  // 因此成功和错误回调都要先核对本轮标识，避免旧回复覆盖新状态。
  private var generation = UUID()
  var syncEnabled = false
  let imageImport: ImageScheduleImport

  /// 云端导入可能使本轮上下文、待确认目标或撤销按钮失效。
  func invalidateConversationState() {
    imageImport.cancel()
    pending = nil
    clarification = nil
    generation = UUID()
    isProcessing = false
    shouldHighlightMirror = false
    lastCreation = nil
    lastClear = nil
  }

  var isProcessing: Bool = false
  var shouldHighlightMirror: Bool = false

  init(
    modelContext: ModelContext,
    settingsStore: any AgentSettings,
    openAIClient: OpenAIClient,
    notificationManager: any ReminderScheduling
  ) {
    self.modelContext = modelContext
    self.settingsStore = settingsStore
    self.openAIClient = openAIClient
    self.imageImport = ImageScheduleImport(client: openAIClient) {
      settingsStore.imageConfiguration
    }
    self.notificationManager = notificationManager
  }

  /// 只接受聊天确认或核对页勾选的新增项。同步提交前重新检查时间、重复项和当前库版本。
  func importImageSchedule(_ rows: [ImageScheduleDraft]) throws {
    guard !isProcessing else { throw NudgeKernel.Clarification("正在处理上一条消息，请稍后再试。") }
    let review = try ImageScheduleDraft.review(
      rows, items: modelContext.fetch(FetchDescriptor<NudgeItem>()))
    let message = try review.commit(
      in: modelContext, notifications: notificationManager, source: .chat,
      acknowledgement: "已从图片添加 \(rows.count) 条日程。")
    invalidateConversationState()
    if rows.count == 1, let item = message.linkedItems?.first {
      lastCreation = (message.id, item.id, item.updatedAt)
    }
  }

  // MARK: - Chat Flow

  func sendMessage(_ rawText: String, source: ChatMessageSource = .chat) async {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    let userMessage = ChatMessage(
      role: .user,
      content: trimmed,
      source: source,
      deliveryState: .delivered
    )
    modelContext.insert(userMessage)
    try? modelContext.save()

    if handleImageReply(trimmed, source: source) { return }
    await processUserTurn(for: userMessage, focusedItem: nil)
  }

  /// 图片只接受当前主对话的明确答复。旧确认、跨入口回复和多条候选不能触发批量写入。
  private func handleImageReply(_ input: String, source: ChatMessageSource) -> Bool {
    guard let start = imageImport.started else { return false }
    let ambiguous = pending != nil || clarification != nil
    pending = nil
    clarification = nil
    guard source == .chat else {
      imageImport.cancel()
      return false
    }
    if ["先不加", "不用了", "算了", "取消", "先不改"].contains(input) {
      imageImport.cancel()
      reply("好，没有添加日程。", source: source)
      return true
    }
    guard ["确认", "确认执行", "添加", "加上", "添加日程"].contains(input) else {
      imageImport.cancel()
      return false
    }
    guard !imageImport.reading else {
      reply("还在读取图片，请等我读完再确认。", source: source)
      return true
    }
    guard !ambiguous, Date.now.timeIntervalSince(start) < 300,
      imageImport.rows.count == 1, imageImport.error == nil
    else {
      reply("还没添加。请在图片下方核对要添加的日程。", source: source)
      return true
    }
    do {
      try importImageSchedule(imageImport.rows)
    } catch let question as NudgeKernel.Clarification {
      reply(question.question, source: source)
    } catch {
      reply("没能保存，请重试。", source: source)
    }
    return true
  }

  func retryFailedMessage(_ assistantErrorMessage: ChatMessage) async {
    guard assistantErrorMessage.role == .assistant,
      assistantErrorMessage.deliveryState == .failed
    else {
      return
    }

    let targetTime = assistantErrorMessage.createdAt
    let descriptor = FetchDescriptor<ChatMessage>(
      sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
    )
    let allMessages = (try? modelContext.fetch(descriptor)) ?? []
    guard
      let previousUserMessage = allMessages.first(where: {
        $0.role == .user && $0.createdAt <= targetTime
      })
    else {
      return
    }

    modelContext.delete(assistantErrorMessage)
    try? modelContext.save()

    await processUserTurn(for: previousUserMessage, focusedItem: nil)
  }

  // MARK: - Interactive Notification Flow

  func handleNotificationAction(_ event: NotificationActionEvent) async {
    // 已处理、已改期或已删除的旧通知不能再次修改事项。
    guard let targetItem = fetchItem(by: event.itemID),
      targetItem.status == .active,
      targetItem.notificationIdentifier == event.requestIdentifier
    else { return }

    imageImport.cancel()
    pending = nil
    clarification = nil
    generation = UUID()
    isProcessing = false
    lastCreation = nil
    lastClear = nil
    // 先将主动发出的提醒本身落入对话流（若存在文案），保证通知上下文与主聊天流无缝衔接
    if let prompt = event.nudgePrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
      !prompt.isEmpty
    {
      let proactiveMessage = ChatMessage(
        role: .assistant,
        content: prompt,
        source: .proactiveNudge,
        deliveryState: .delivered,
        createdAt: Date.now.addingTimeInterval(-1),
        mutatedItemIDs: [event.itemID]
      )
      modelContext.insert(proactiveMessage)
    }

    let text: String
    let resolution: OfflineReplyResolver.Resolution?
    switch event.action {
    case .markDone:
      text = "搞定了"
      resolution = .markDone
    case .snooze30m:
      text = "半小时后再叫我"
      resolution = .snooze(seconds: 1800, label: "半小时")
    case let .textReply(reply):
      text = reply
      let parsed = OfflineReplyResolver.resolve(reply)
      resolution = parsed == .unrecognized ? nil : parsed
    }

    let userReply = ChatMessage(
      role: .user, content: text, source: .notificationReply, deliveryState: .delivered)
    modelContext.insert(userReply)
    if let resolution {
      applyNotificationReply(resolution, focusedItem: targetItem)
    } else {
      try? modelContext.save()
      await processNotificationTextReply(userReply: userReply, focusedItem: targetItem)
    }
  }

  /// 切换顶部日程列表的完成状态，同时更新对应提醒。
  func toggleCompletion(for item: NudgeItem) {
    generation = UUID()
    isProcessing = false
    lastCreation = nil
    lastClear = nil
    pending = nil
    clarification = nil
    guard item.kind != .completedLog, item.status == .completed || item.status == .active else {
      return
    }
    if item.status == .completed {
      item.undoCompletion()
    } else {
      item.markCompleted()
    }
    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      reply("这次没能保存，请稍后重试。", source: .chat)
      return
    }
    if item.status == .completed {
      notificationManager.cancelReminder(for: item)
    } else if item.reminderDate != nil {
      notificationManager.scheduleReminder(for: item)
      try? modelContext.save()
    }
  }

  // MARK: - Notification Reconciliation & Data Reset

  /// 对账本地通知：撤销所有不在有效活跃提醒集合中的孤儿通知，并补齐缺失的未来提醒
  func reconcileNotifications() async {
    _ = try? ScheduleClear.purgeExpired(in: modelContext)
    guard let initial = try? modelContext.fetch(FetchDescriptor<NudgeItem>()) else { return }
    let didMutate = await notificationManager.syncPendingNotifications {
      let items = (try? self.modelContext.fetch(FetchDescriptor<NudgeItem>())) ?? initial
      return items.filter { !$0.isDeleted && $0.status == .active && $0.reminderDate != nil }
    }
    if didMutate {
      try? modelContext.save()
    }
  }

  var isClearingChat: Bool {
    if case .clearChat = pending { return true }
    return false
  }

  /// 仅删除 ChatMessage，SwiftData 的 nullify 关系会保留日程和通知标识。
  func clearConversation() throws {
    try eraseRecords(includingSchedule: false)
  }

  /// 仅由设置中的永久删除确认触发，不作为模型工具提供。
  func clearAllData() throws {
    try eraseRecords(includingSchedule: true)
    notificationManager.removeAllReminders()
  }

  /// 在同一次保存中删除指定记录。保存失败时回滚，成功后使旧确认和未完成的模型请求失效。
  private func eraseRecords(includingSchedule: Bool) throws {
    let items = includingSchedule ? try modelContext.fetch(FetchDescriptor<NudgeItem>()) : []
    let history = try modelContext.fetch(FetchDescriptor<ChatMessage>())
    if modelContext.hasChanges { try modelContext.save() }
    for message in history { modelContext.delete(message) }
    for item in items { modelContext.delete(item) }
    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    invalidateConversationState()
  }

  private func requestChatClear(_ input: String, source: ChatMessageSource) -> Bool {
    let command = input.trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!")))
    guard
      command.wholeMatch(
        of: #/(?:请)?(?:帮我)?(?:清空|清除|删除)(?:全部|所有)?(?:对话|聊天|消息)(?:记录)?(?:[，, ]*(?:保留日程|日程保留))?/#)
        != nil
    else { return false }
    clarification = nil
    pending = .clearChat(expiry: .now.addingTimeInterval(300))
    let question =
      syncEnabled
      ? "清空对话会同步到 iCloud 和其他设备，无法恢复。日程、提醒和回收站会保留。确认清空吗？"
      : "清空本机的全部对话吗？日程、提醒和回收站会保留。对话清空后无法恢复。"
    confirmationMessageID = reply(question, source: source)
    return true
  }

  // MARK: - Internal Execution

  private func processUserTurn(
    for userMessage: ChatMessage,
    focusedItem: NudgeItem?
  ) async {
    if ["撤销", "撤销清除", "撤销删除"].contains(userMessage.content), let id = undoMessageID {
      undoLastChange(id)
      return
    }
    let previous = pending
    let recent = lastCreation
    var dateDraft: DeadlineDraft?
    if case let .date(draft) = pending { dateDraft = draft }
    if handleConfirmation(userMessage.content, source: userMessage.source) { return }
    if userMessage.content.contains(#/(清空|删除|清除|抹掉)(本机的?)?(全部|所有)数据/#) {
      reply("没有改动。若要永久清空，请打开「设置 → 数据管理 → 清空全部数据」。", source: userMessage.source)
      return
    }
    if let query = ScheduleQuery(userMessage.content) {
      clarification = nil
      do {
        let items = try modelContext.fetch(FetchDescriptor<NudgeItem>())
        reply(query.answer(items), source: userMessage.source)
      } catch {
        reply("暂时无法读取日程，请稍后重试。", source: userMessage.source)
      }
      return
    }
    if requestChatClear(userMessage.content, source: userMessage.source) { return }
    if handleTrashCommand(userMessage.content, source: userMessage.source) { return }
    if focusedItem == nil, handleOverdue(userMessage, previous: previous) { return }
    if clarification == nil, focusedItem == nil {
      do {
        if dateDraft != nil || userMessage.content.contains(#/[号日:：]/#),
          let result = try DeadlineDraft.parse(
            userMessage.content, previous: dateDraft,
            source: userMessage.source, items: modelContext.fetch(FetchDescriptor<NudgeItem>()))
        {
          switch result {
          case let .ask(draft, question):
            pending = .date(draft)
            reply(question, source: userMessage.source)
          case let .save(review, acknowledgement):
            commit(review, source: userMessage.source, acknowledgement: acknowledgement)
          }
          return
        }
        if let review = try SimpleCapture.completedActivity(userMessage.content, in: modelContext),
          !review.needsConfirmation, let activity = review.proposal.createdItems.first
        {
          commit(review, source: userMessage.source, acknowledgement: "已记下今天的\(activity.content)。")
          return
        }
        if let review = try SimpleCapture.review(for: userMessage, in: modelContext),
          !review.needsConfirmation
        {
          #if DEBUG
            testRoute = "local"
          #endif
          commit(review, source: userMessage.source, acknowledgement: "已记下，暂不排期。")
          return
        }
      } catch let question as NudgeKernel.Clarification {
        reply(question.question, source: userMessage.source)
        return
      } catch {
        reply("暂时无法读取待办，请稍后重试。", source: userMessage.source)
        return
      }
    }
    if let recent, let item = fetchItem(by: recent.itemID),
      item.status == .active, item.updatedAt == recent.revision, item.kind == .scheduledAction,
      Date.now.timeIntervalSince(item.updatedAt) < 300,
      let change = SimpleReminder.correction(userMessage.content, title: item.content),
      let all = try? modelContext.fetch(FetchDescriptor<NudgeItem>())
    {
      let time = NudgeDateParser.formatLocalISO(change.date)
      let dto = NudgeTurnResponseDTO(
        assistantReply: "",
        itemUpdates: [
          .init(
            itemID: item.id.uuidString, action: .reschedule, newTargetTimeISO: time,
            newReminderTimeISO: time, newNudgePrompt: "到时间啦，记得\(item.content)。")
        ])
      if let review = try? TurnReview.check(dto, input: userMessage.content, items: all) {
        commit(
          review, source: userMessage.source,
          acknowledgement: "好，改成\(change.when)提醒你\(item.content)。")
        return
      }
    }
    if let simple = SimpleReminder(userMessage.content),
      let items = try? modelContext.fetch(FetchDescriptor<NudgeItem>()),
      TurnReview.unresolvedIntent(userMessage.content, items: items) == nil,
      !items.contains(where: { $0.status == .active && $0.content == simple.title }),
      let review = try? TurnReview.check(simple.proposal, input: userMessage.content, items: items)
    {
      clarification = nil
      #if DEBUG
        testRoute = "local"
      #endif
      commit(
        review, source: userMessage.source, acknowledgement: "好，\(simple.when)提醒你\(simple.title)。")
      return
    }
    guard settingsStore.isConfigured else {
      let tip = ChatMessage(
        role: .assistant,
        content: "先去设置里填一下 API Key 和接口地址，我就能开始帮你记节奏啦。",
        source: userMessage.source,
        deliveryState: .failed,
        errorMessage: OpenAIClientError.missingConfiguration.localizedDescription
      )
      modelContext.insert(tip)
      try? modelContext.save()
      return
    }

    let requestGeneration = generation
    isProcessing = true
    defer { if generation == requestGeneration { isProcessing = false } }

    do {
      try await executeTurnWithToolAgentAndFallback(
        userInput: userMessage.content,
        excludingMessageID: userMessage.id,
        focusedItem: focusedItem,
        source: userMessage.source,
        timeoutInterval: 30
      )
    } catch {
      guard requestGeneration == generation else { return }
      let errorMessage = ChatMessage(
        role: .assistant,
        content: "刚刚脑子转了个弯没连上，点一下可以重试。",
        source: userMessage.source,
        deliveryState: .failed,
        errorMessage: error.localizedDescription
      )
      modelContext.insert(errorMessage)
      try? modelContext.save()
    }
  }

  /// 锁屏/横幅文本回复：限时 10 秒调用 AI（Tool-Calling + 传统 JSON 降级），超时或无网则走本地离线规则兜底
  private func processNotificationTextReply(
    userReply: ChatMessage,
    focusedItem: NudgeItem
  ) async {
    let originalGeneration = generation
    let originalRevision = focusedItem.updatedAt
    let replyText = userReply.content
    let replyID = userReply.id
    if settingsStore.isConfigured {
      do {
        try await withThrowingTaskGroup(of: Bool.self) { group in
          group.addTask { @MainActor [weak self] in
            guard let self, self.generation == originalGeneration else { return false }
            try await self.executeTurnWithToolAgentAndFallback(
              userInput: replyText,
              excludingMessageID: replyID,
              focusedItem: focusedItem,
              source: .notificationReply,
              timeoutInterval: 10
            )
            return true
          }
          group.addTask {
            try await Task.sleep(for: .seconds(10))
            return false
          }

          let completed = try await group.next()
          group.cancelAll()
          // 超时后等待工具任务收尾，已落库的操作不能再执行离线兜底。
          if completed == false {
            _ = try await group.next()
          }
        }
        return
      } catch {
        // 超时或请求失败时，仅对仍有效的原事项应用离线规则。
      }
    }

    guard originalGeneration == generation, focusedItem.updatedAt == originalRevision else {
      return
    }
    applyNotificationReply(OfflineReplyResolver.resolve(replyText), focusedItem: focusedItem)
  }

  @discardableResult
  private func reply(_ content: String, source: ChatMessageSource, mirror: Bool = false) -> UUID? {
    let message = ChatMessage(
      role: .assistant, content: content, source: source,
      deliveryState: .delivered, highlightsMirror: mirror)
    modelContext.insert(message)
    if mirror { shouldHighlightMirror = true }
    do {
      try modelContext.save()
      return message.id
    } catch {
      modelContext.rollback()
      pending = nil
      return nil
    }
  }

  /// 从完成列表选定原记录，等用户给出时间后才改动。
  func correctFootprint(_ item: NudgeItem, source: ChatMessageSource) {
    guard !isProcessing, item.kind == .completedLog, item.status == .completed else { return }
    invalidateConversationState()
    let draft = OverdueDraft(source: source, original: .init(item, source: source))
    pending = .overdue(draft)
    reply(draft.question, source: source)
  }

  private func handleOverdue(_ message: ChatMessage, previous: Pending?) -> Bool {
    let source = message.source
    guard source == .chat || source == .menuBar else { return false }
    let text = message.content
    if case let .overdue(draft) = previous {
      guard draft.source == source else {
        reply("请回到原对话重新补录事项和时间。", source: source)
        return true
      }
      continueOverdue(draft, input: text)
      return true
    }
    guard text.contains("逾期") else { return false }
    clarification = nil
    if text.wholeMatch(of: #/(?:没|未|没有)完成[啊呀，, ]*是?逾期了?[。！!]?/#) != nil {
      guard case let .footprint(ref) = previous, ref.source == source,
        Date.now.timeIntervalSince(ref.revision) < 300, let item = fetchItem(by: ref.id),
        item.updatedAt == ref.revision
      else {
        reply("要更正哪一条？请在完成列表中点「… → 更正为逾期待办」。", source: source)
        return true
      }
      correctFootprint(item, source: source)
      return true
    }
    guard text.contains(#/补记|记一下|记下|记录/#) else { return false }
    continueOverdue(OverdueDraft(source: source), input: text)
    return true
  }

  private func continueOverdue(_ draft: OverdueDraft, input: String) {
    var draft = draft
    do {
      guard let target = try draft.read(input) else {
        pending = .overdue(draft)
        reply(draft.question, source: draft.source)
        return
      }
      let (message, item) = try draft.save(target, in: modelContext)
      if draft.original == nil { lastCreation = (message.id, item.id, item.updatedAt) }
    } catch let ask as NudgeKernel.Clarification {
      reply(ask.question, source: draft.source)
    } catch {
      reply("没能保存这条逾期待办，请稍后重试。", source: draft.source)
    }
  }

  // MARK: - Confirmation

  /// 只接受最新确认气泡的操作，忽略历史按钮和重复点击。
  func respond(to messageID: UUID, confirmed: Bool) async {
    guard !isProcessing, messageID == confirmationMessageID else { return }
    await sendMessage(confirmed ? "确认" : "先不改")
  }

  private func handleConfirmation(_ text: String, source: ChatMessageSource) -> Bool {
    generation = UUID()
    isProcessing = false
    lastCreation = nil
    lastClear = nil
    let previous = pending
    pending = nil
    if ["先不改", "不确认", "全部保留", "都保留"].contains(text)
      || (previous != nil && ["不用了", "算了", "取消"].contains(text))
    {
      clarification = nil
      reply("好，这批操作没有执行。", source: source)
      return true
    }
    guard ["确认", "确认执行"].contains(text) else { return false }
    clarification = nil
    guard let previous else {
      reply("没有仍然有效的待确认操作。能重新说一下要做什么吗？", source: source)
      return true
    }
    switch previous {
    case let .changes(review): commit(review, source: source)
    case let .trash(plan): commitTrash(plan, source: source)
    case let .overdue(draft) where draft.source == source:
      continueOverdue(draft, input: text)
    case .footprint, .overdue:
      reply("没有待确认的操作。", source: source)
    case .date:
      reply("还缺少具体时间。请告诉我哪件事、哪天几点截止或提醒？", source: source)
    case let .clearChat(expiry):
      guard expiry > .now else {
        reply("确认已过期，对话已保留。", source: source)
        return true
      }
      do { try clearConversation() } catch { reply("清空失败，原对话已保留。", source: source) }
    }
    return true
  }

  // MARK: - Model Proposals

  private func executeTurnWithToolAgentAndFallback(
    userInput: String, excludingMessageID: UUID, focusedItem: NudgeItem?,
    source: ChatMessageSource, timeoutInterval: TimeInterval
  ) async throws {
    let token = generation
    let draft = clarification
    clarification = nil
    #if DEBUG
      testRoute = "rejected"
    #endif
    let context = buildContextSnapshots(excludingMessageID: excludingMessageID)
    let conversation = NudgePromptBuilder.buildToolAgentMessages(
      userInput: userInput, now: context.today, calendar: context.calendar, timeZone: .current,
      todayFootprints: context.footprints, activeItems: context.activeItems,
      recentDismissedItems: context.recentDismissedItems, recentMessages: context.recentMessages,
      focusedItem: focusedItem.map { makeSnapshot(from: $0) }
    )
    do {
      let dto: NudgeTurnResponseDTO
      do {
        let step = try await openAIClient.completeToolStep(
          messages: conversation, tools: NudgeToolDefinitions.allTools(),
          configuration: settingsStore.makeClientConfiguration(timeoutInterval: timeoutInterval))
        try Task.checkCancellation()
        guard token == generation else { return }
        #if DEBUG
          testRoute = step.hasToolCalls ? "tools" : "text"
        #endif
        if step.hasToolCalls {
          guard !Self.isQuestion(step.content ?? "") else {
            throw NudgeKernel.Clarification("这次没有执行。能再明确一下具体事项和时间吗？")
          }
          dto = try NudgeKernel.propose(
            step.toolCalls, input: userInput, items: fetchAllItems(), now: .now)
        } else {
          dto = .init(assistantReply: step.content ?? "")
        }
      } catch let OpenAIClientError.httpError(code, _) where code == 400 || code == 422 {
        guard token == generation else { return }
        try Task.checkCancellation()
        dto = try await executeAICall(
          userInput: userInput, excludingMessageID: excludingMessageID,
          focusedItem: focusedItem, timeoutInterval: timeoutInterval)
      }
      try Task.checkCancellation()
      guard token == generation else { return }
      #if DEBUG
        if testRoute == "rejected" {
          testRoute =
            dto.createdItems.isEmpty && dto.itemUpdates.isEmpty ? "json_text" : "json_actions"
        }
      #endif
      if let partial = ClarificationDraft(userInput, items: fetchAllItems()) {
        clarification = partial
        #if DEBUG
          testRoute = "blocked_action"
        #endif
        reply(partial.question, source: source)
        return
      }
      let answer = dto.assistantReply
      let hasActions = !dto.createdItems.isEmpty || !dto.itemUpdates.isEmpty
      if hasActions || !(answer.contains("？") || answer.contains("?")),
        let question = TurnReview.unresolvedIntent(userInput, items: fetchAllItems())
      {
        #if DEBUG
          testRoute = hasActions ? "blocked_action" : "local_question"
        #endif
        throw NudgeKernel.Clarification(question)
      }
      if !hasActions {
        if answer.isEmpty
          || Self.isUnsupportedAcknowledgement(userInput: userInput, assistantReply: answer)
        {
          #if DEBUG
            testRoute = "rejected"
          #endif
          throw NudgeKernel.Clarification()
        }
        reply(
          answer, source: source, mirror: dto.suggestMirrorGlance || Self.isMirrorQuery(userInput))
        return
      }
      guard !Self.isQuestion(answer) else { throw NudgeKernel.Clarification() }
      let items = try modelContext.fetch(FetchDescriptor<NudgeItem>())
      let plan = draft?.merge(dto, answer: userInput, items: items) ?? dto
      let review = try TurnReview.check(
        plan, input: userInput, items: items,
        continuesDraft: draft != nil)
      if review.needsConfirmation {
        pending = .changes(review)
        confirmationMessageID = reply("\(review.preview)\n这样安排可以吗？", source: source)
      } else {
        commit(review, source: source)
      }
    } catch let ask as NudgeKernel.Clarification {
      if token == generation { reply(ask.question, source: source) }
    } catch is DecodingError {
      if token == generation { reply(NudgeKernel.Clarification().question, source: source) }
    } catch OpenAIClientError.invalidJSONPayload {
      if token == generation { reply(NudgeKernel.Clarification().question, source: source) }
    }
  }

  private static func isQuestion(_ text: String) -> Bool {
    ["？", "?", "请确认", "不确定", "请问", "哪一", "需要确认"].contains(where: text.contains)
  }

  private static func isMirrorQuery(_ text: String) -> Bool {
    let lower = text.lowercased()
    let triggers = ["还剩", "没干", "做了啥", "干了啥", "足迹", "进度", "今天还有", "今日"]
    return triggers.contains(where: { lower.contains($0) })
  }

  private static func isUnsupportedAcknowledgement(userInput: String, assistantReply: String?)
    -> Bool
  {
    let replyLower = (assistantReply ?? "").lowercased()
    // 模型正在向用户反问确认具体对象（包含问号或歧义选择词），属于合理追问，直接放行
    let clarificationSignals = ["？", "?", "哪一个", "哪一条", "哪件", "指的是", "是说", "还是"]
    if clarificationSignals.contains(where: { replyLower.contains($0) }) {
      return false
    }

    let inputLower = userInput.lowercased()
    let actionTriggers = [
      "提醒", "分钟后", "秒后", "小时后", "点", "完成", "搞定", "发了",
      "划掉", "取消", "不做", "推迟", "延后", "往后推", "提前",
      "改到", "挪到", "算了", "刚", "想去", "待会", "明天", "明晚", "今晚",
    ]
    guard actionTriggers.contains(where: { inputLower.contains($0) }) else {
      return false
    }

    let confirmationPhrases = [
      "记下", "记着", "已", "提醒你", "叫你", "划掉", "改期", "改到",
      "挪到", "推迟", "搞定", "安排", "好的", "好嘞", "没问题", "收到",
    ]
    return confirmationPhrases.contains(where: { replyLower.contains($0) })
  }

  private func executeAICall(
    userInput: String,
    excludingMessageID: UUID,
    focusedItem: NudgeItem?,
    timeoutInterval: TimeInterval
  ) async throws -> NudgeTurnResponseDTO {
    let strictMessages = buildPromptMessages(
      userInput: userInput,
      excludingMessageID: excludingMessageID,
      focusedItem: focusedItem,
      includeJSONFallbackInstruction: false
    )
    let fallbackMessages = buildPromptMessages(
      userInput: userInput,
      excludingMessageID: excludingMessageID,
      focusedItem: focusedItem,
      includeJSONFallbackInstruction: true
    )
    let config = settingsStore.makeClientConfiguration(timeoutInterval: timeoutInterval)
    return try await openAIClient.completeNudgeTurn(
      strictMessages: strictMessages,
      fallbackMessages: fallbackMessages,
      configuration: config
    )
  }

  private struct ContextSnapshots {
    let today: Date
    let calendar: Calendar
    let footprints: [NudgeContextItemSnapshot]
    let activeItems: [NudgeContextItemSnapshot]
    let recentDismissedItems: [NudgeContextItemSnapshot]
    let recentMessages: [NudgeChatHistorySnapshot]
  }

  private func buildContextSnapshots(excludingMessageID: UUID) -> ContextSnapshots {
    let allItems = fetchAllItems()
    let today = Date.now
    let calendar = Calendar.current

    let footprints =
      allItems
      .filter { $0.isFootprint(on: today, calendar: calendar) }
      .sorted { ($0.completedAt ?? $0.createdAt) < ($1.completedAt ?? $1.createdAt) }
      .map { makeSnapshot(from: $0) }

    let activeItems =
      allItems
      .filter { $0.status == .active }
      .sorted(by: NudgeItem.mirrorUrgencyComparator)
      .map { makeSnapshot(from: $0) }

    let recentDismissedItems =
      allItems
      .filter {
        ($0.status == .dismissed || $0.status == .deferred)
          && calendar.isDate($0.updatedAt, inSameDayAs: today)
      }
      .sorted { $0.updatedAt > $1.updatedAt }
      .prefix(10)
      .map { makeSnapshot(from: $0) }

    let recentMessages = fetchRecentDeliveredMessages(excludingID: excludingMessageID, limit: 6)

    return ContextSnapshots(
      today: today,
      calendar: calendar,
      footprints: footprints,
      activeItems: activeItems,
      recentDismissedItems: Array(recentDismissedItems),
      recentMessages: recentMessages
    )
  }

  private func buildPromptMessages(
    userInput: String,
    excludingMessageID: UUID,
    focusedItem: NudgeItem?,
    includeJSONFallbackInstruction: Bool
  ) -> [AIChatTurnMessage] {
    let context = buildContextSnapshots(excludingMessageID: excludingMessageID)
    return NudgePromptBuilder.buildMessages(
      userInput: userInput,
      now: context.today,
      calendar: context.calendar,
      timeZone: .current,
      todayFootprints: context.footprints,
      activeItems: context.activeItems,
      recentDismissedItems: context.recentDismissedItems,
      recentMessages: context.recentMessages,
      focusedItem: focusedItem.map { makeSnapshot(from: $0) },
      includeJSONFallbackInstruction: includeJSONFallbackInstruction
    )
  }

  // MARK: - Trash and Undo

  private func handleTrashCommand(_ text: String, source: ChatMessageSource) -> Bool {
    guard ["删", "清除", "清空", "清理", "移除", "恢复", "还原", "找回", "回收站"].contains(where: text.contains)
    else { return false }
    do {
      try ScheduleClear.purgeExpired(in: modelContext)
      let items = try modelContext.fetch(FetchDescriptor<NudgeItem>())
      guard let plan = try ScheduleClear.parse(text, items: items) else { return false }
      if plan.entries.count > 1 {
        pending = .trash(plan)
        confirmationMessageID = reply(plan.prompt, source: source)
      } else {
        commitTrash(plan, source: source)
      }
    } catch let ask as NudgeKernel.Clarification {
      reply(ask.question, source: source)
    } catch {
      reply("无法读取本地日程，未执行操作。", source: source)
    }
    clarification = nil
    return true
  }

  func toggleTrash(_ item: NudgeItem) {
    guard !isProcessing, !item.isDeleted, item.modelContext != nil else { return }
    generation = UUID()
    pending = nil
    clarification = nil
    lastCreation = nil
    lastClear = nil
    commitTrash(.init(items: [item], scope: "指定"), source: .chat)
  }

  private func commitTrash(_ plan: ScheduleClear, source: ChatMessageSource) {
    do {
      let messageID = try plan.apply(
        in: modelContext, notifications: notificationManager, source: source)
      if !plan.restoring {
        let ids = Set(plan.entries.map(\.id))
        let trashed = fetchAllItems().filter { ids.contains($0.id) && $0.status == .cleared }
        if trashed.count == ids.count {
          lastClear = (messageID, .init(items: trashed, scope: "刚清除"))
        }
      }
    } catch let ask as NudgeKernel.Clarification {
      reply(ask.question, source: source)
    } catch {
      reply("这次没能保存，原日程未变动。", source: source)
    }
  }

  func undoLastChange(_ messageID: UUID) {
    if let lastClear, lastClear.messageID == messageID, !isProcessing {
      self.lastClear = nil
      commitTrash(lastClear.restore, source: .chat)
      return
    }
    guard !isProcessing, let last = lastCreation, last.messageID == messageID else { return }
    lastCreation = nil
    lastClear = nil
    guard let item = fetchItem(by: last.itemID), item.updatedAt == last.revision,
      item.status == .active, item.originMessage?.id == messageID
    else {
      reply("这件事已经变动，保留了最新安排。", source: .chat)
      return
    }
    item.markDismissed()
    do {
      try modelContext.save()
      notificationManager.cancelReminder(for: item)
      reply("已撤销「\(item.content)」。", source: .chat)
    } catch {
      modelContext.rollback()
      lastCreation = last
      reply("撤销没有保存，请重试。", source: .chat)
    }
  }

  private func commit(
    _ review: TurnReview, source: ChatMessageSource, acknowledgement: String? = nil
  ) {
    do {
      let message = try review.commit(
        in: modelContext, notifications: notificationManager, source: source,
        acknowledgement: acknowledgement)
      if review.proposal.createdItems.count == 1, review.proposal.itemUpdates.isEmpty,
        let item = message.linkedItems?.first
      {
        if item.status == .active {
          lastCreation = (message.id, item.id, item.updatedAt)
        } else if item.kind == .completedLog {
          pending = .footprint(.init(item, source: source))
        }
      }
    } catch let ask as NudgeKernel.Clarification {
      reply(ask.question, source: source)
    } catch {
      reply("没能保存，这批操作没有执行。", source: source)
    }
  }

  // MARK: - Offline Fallback for Notification Reply

  private func applyNotificationReply(
    _ resolution: OfflineReplyResolver.Resolution,
    focusedItem: NudgeItem
  ) {
    guard focusedItem.status == .active else { return }
    var mutatedIDs: [UUID] = []
    var capsules: [ChatActionCapsule] = []
    let replyContent: String

    switch resolution {
    case .markDone:
      focusedItem.markCompleted()
      mutatedIDs.append(focusedItem.id)
      capsules.append(
        ChatActionCapsule(
          itemID: focusedItem.id,
          actionKind: .completed,
          title: focusedItem.content
        ))
      replyContent = "收到，「\(focusedItem.content)」已记作完成。"

    case let .snooze(seconds, label):
      let nextDate = Date.now.addingTimeInterval(seconds)
      let prompt = "\(label)到啦，「\(focusedItem.content)」现在方便处理吗？"
      focusedItem.reschedule(
        reminderDate: nextDate,
        nudgePrompt: prompt,
        isDeferral: true
      )
      mutatedIDs.append(focusedItem.id)
      capsules.append(
        ChatActionCapsule(
          itemID: focusedItem.id,
          actionKind: .rescheduled,
          title: focusedItem.content,
          timeText: Self.formatCapsuleTime(nextDate)
        ))
      replyContent = "好的，\(label)后再叫你。"

    case .dismiss:
      focusedItem.markDismissed()
      mutatedIDs.append(focusedItem.id)
      capsules.append(
        ChatActionCapsule(
          itemID: focusedItem.id,
          actionKind: .dismissed,
          title: focusedItem.content
        ))
      replyContent = "没问题，「\(focusedItem.content)」先划掉了。"

    case .unrecognized:
      replyContent = "提醒没有变动。你想标记完成、取消，还是延后具体多久？"
    }

    let assistantMsg = ChatMessage(
      role: .assistant,
      content: replyContent,
      source: .notificationReply,
      deliveryState: .delivered,
      mutatedItemIDs: mutatedIDs,
      actionCapsules: capsules
    )
    modelContext.insert(assistantMsg)
    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      reply("没能保存回复，提醒没有变动。", source: .notificationReply)
      return
    }
    switch resolution {
    case .snooze:
      notificationManager.scheduleReminder(for: focusedItem)
      try? modelContext.save()
    case .dismiss, .markDone:
      notificationManager.cancelReminder(for: focusedItem)
    case .unrecognized:
      break
    }
  }

  private static func formatCapsuleTime(_ date: Date?) -> String? {
    guard let date else { return nil }
    let calendar = Calendar.current
    let timeFormatter = DateFormatter()
    timeFormatter.locale = Locale(identifier: "zh_CN")
    timeFormatter.dateFormat = "HH:mm"
    let timeText = timeFormatter.string(from: date)

    if calendar.isDateInToday(date) {
      return timeText
    }
    if calendar.isDateInTomorrow(date) {
      return "明天 \(timeText)"
    }
    let fullFormatter = DateFormatter()
    fullFormatter.locale = Locale(identifier: "zh_CN")
    fullFormatter.dateFormat = "M月d日 HH:mm"
    return fullFormatter.string(from: date)
  }

  // MARK: - SwiftData Queries

  private func fetchItem(by id: UUID) -> NudgeItem? {
    let descriptor = FetchDescriptor<NudgeItem>(
      predicate: #Predicate { $0.id == id }
    )
    return try? modelContext.fetch(descriptor).first
  }

  private func fetchAllItems() -> [NudgeItem] {
    let descriptor = FetchDescriptor<NudgeItem>(
      sortBy: [SortDescriptor(\.createdAt, order: .forward)]
    )
    return (try? modelContext.fetch(descriptor)) ?? []
  }

  private func fetchRecentDeliveredMessages(excludingID: UUID, limit: Int)
    -> [NudgeChatHistorySnapshot]
  {
    let descriptor = FetchDescriptor<ChatMessage>(
      sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
    )
    let messages = (try? modelContext.fetch(descriptor)) ?? []
    let filtered =
      messages
      .filter { $0.id != excludingID && $0.deliveryState == .delivered }
      .prefix(limit)
      .reversed()

    return filtered.map {
      NudgeChatHistorySnapshot(
        role: $0.role,
        content: $0.content,
        source: $0.source,
        createdAt: $0.createdAt
      )
    }
  }

  private func makeSnapshot(from item: NudgeItem) -> NudgeContextItemSnapshot {
    NudgeContextItemSnapshot(
      id: item.id,
      kind: item.kind,
      status: item.status,
      content: item.content,
      targetDate: item.targetDate,
      reminderDate: item.reminderDate,
      nudgePrompt: item.nudgePrompt,
      deferCount: item.deferCount,
      createdAt: item.createdAt,
      completedAt: item.completedAt
    )
  }
}
