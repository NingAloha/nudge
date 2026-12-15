import Foundation

/// 工具调用与 JSON 降级共用同一套写入前检查。任何一项不确定，整批暂停。
@MainActor
struct TurnReview {
  let proposal: NudgeTurnResponseDTO
  let preview: String
  let needsConfirmation: Bool
  private let revisions: [UUID: Date]
  private let expires: Date

  private init(
    proposal: NudgeTurnResponseDTO, preview: String, needsConfirmation: Bool,
    revisions: [UUID: Date], expires: Date
  ) {
    self.proposal = proposal
    self.preview = preview
    self.needsConfirmation = needsConfirmation
    self.revisions = revisions
    self.expires = expires
  }

  /// 用户仍在犹豫或同时要求做与不做时，不生成可被一句“确认”授权的单边方案。
  static func unresolvedIntent(_ input: String, items: [NudgeItem]) -> String? {
    if ["具体做什么", "内容待定", "内容待补充", "还没想好做什么"].contains(where: input.contains) {
      return "你希望我提醒你做什么？告诉我具体内容后再安排。"
    }
    if input.contains("或") || input.contains("二选一")
      || input.range(of: #"[三四五六七八九]([四五六七八九十])点"#, options: .regularExpression) != nil
    {
      return "你希望选哪个时间或事项？请告诉我最终选择，我再安排。"
    }
    // 即使模型已猜出一个或多个 UUID，用户只说了共同的词也不能据此授权。
    if !["全部", "都", "两份", "两个", "一起"].contains(where: input.contains) {
      let active = items.filter { $0.isActiveAction && $0.content.count >= 2 }
      let groups = Dictionary(grouping: active) { String($0.content.suffix(2)) }
      for (suffix, group) in groups where group.count > 1 && input.contains(suffix) {
        let hasQualifier = group.contains { item in
          let name = item.content
          return input.contains(name)
            || (name.count >= 4 && input.contains(String(name.dropLast(2).suffix(2))))
        }
        if !hasQualifier {
          let choices = group.prefix(4).map { "「\($0.content)」" }.joined(separator: "、")
          return "有多项和“\(suffix)”有关。你指的是\(choices)中的哪一项？"
        }
      }
    }
    let vagueTime = [
      "晚点", "待会", "等下", "稍后", "等会", "过会", "某天", "某个时间", "老时间", "原来的时间", "改天", "挪一点", "过几天", "有空",
      "回头", "一会儿", "一阵子",
    ]
    let periods = ["明早", "明晚", "明天早上", "明天晚上", "明天下午", "今晚", "下午", "早上", "晚上", "中午", "下周"]
    let timeAction = ["提醒", "改到", "挪到", "推迟", "延后", "再叫", "叫我", "改成"]
    let clock = input.range(of: #"[0-9零一二两三四五六七八九十]+(点|时|[:：])"#, options: .regularExpression)
    if vagueTime.contains(where: input.contains)
      || (timeAction.contains(where: input.contains) && periods.contains(where: input.contains)
        && clock == nil)
    {
      return "我先不改。你想安排在哪天几点，还是从现在起多久后提醒？"
    }
    let hesitation = ["不确定", "没想好", "拿不准", "没决定", "再看看", "没想清楚", "顺序不记得", "记不清", "猜是哪个"]
    let actions = ["取消", "完成", "划掉", "推迟", "改期", "删除", "提醒", "提前"]
    let clauses = input.components(separatedBy: CharacterSet(charactersIn: "，,；;。！!\n"))
    let conflict = actions.contains { verb in
      let matching = clauses.filter { $0.contains(verb) }
      let negatives = matching.filter { clause in
        ["别", "不要", "不用", "先不"].contains { clause.contains($0 + verb) }
      }
      return !negatives.isEmpty && negatives.count < matching.count
    }
    guard conflict || hesitation.contains(where: input.contains) else { return nil }
    if input.contains("取消") {
      let candidates = items.filter { item in
        guard item.status == .active, item.content.count >= 2 else { return false }
        return input.contains(String(item.content.suffix(2)))
      }.prefix(4).map { "「\($0.content)」" }
      if candidates.count > 1 {
        return "我先保留\(candidates.joined(separator: "、"))。你想全部保留，还是取消其中哪一项？"
      }
      return "我先不改。你想保留原安排，还是取消某一项？请告诉我具体名称。"
    }
    return "我先不改。你想维持原安排，还是调整某件事？如果要调整，请告诉我具体事项和时间。"
  }

  /// 模型有时把明确改期返回成同名新增，只在唯一精确匹配时修正为可确认的改期。
  private static func normalizeReschedule(
    _ proposal: NudgeTurnResponseDTO, input: String,
    items: [NudgeItem]
  ) throws -> NudgeTurnResponseDTO {
    guard ["改成", "改到", "挪到", "改为", "推迟到", "延后到"].contains(where: input.contains),
      proposal.createdItems.count == 1, proposal.itemUpdates.isEmpty,
      let created = proposal.createdItems.first, created.kind == .scheduledAction
    else { return proposal }
    let matches = items.filter { $0.isActiveAction && $0.content == created.content }
    guard let match = matches.first else { return proposal }
    guard matches.count == 1 else {
      throw NudgeKernel.Clarification("有多件同名事项。你要修改原定什么时间的那一件？")
    }
    let change = NudgeItemUpdateDTO(
      itemID: match.id.uuidString, action: .reschedule,
      newTargetTimeISO: created.targetTimeISO, newReminderTimeISO: created.reminderTimeISO,
      newNudgePrompt: created.nudgePrompt)
    return .init(assistantReply: proposal.assistantReply, itemUpdates: [change])
  }

  /// 校验整批新增和更新，生成预览并决定是否需要用户确认。
  ///
  /// - Throws: 无法安全确定用户意图或执行参数时抛出 `NudgeKernel.Clarification`。
  static func check(
    _ proposed: NudgeTurnResponseDTO, input: String, items: [NudgeItem],
    continuesDraft: Bool = false, reviewedImage: Bool = false, now: Date = .now
  ) throws -> Self {
    typealias Ask = NudgeKernel.Clarification
    let dto = try normalizeReschedule(proposed, input: input, items: items)
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.wholeMatch(of: #/就记这个就行了?[。！!]?/#) != nil {
      throw Ask("要记录哪件事？请告诉我名称和状态。")
    }
    // 逾期之后仍可明确完成已有待办，不能仅凭经过的时刻新增完成记录。
    let missed = #/错过|未参加|没参加|未完成|没完成|没有完成|没做完|没去|未提交|没交|没开/#
    let overdue = text.contains("逾期")
    let explicitlyDone = text.contains(#/标记(?:为)?完成|已经?(?:交了|提交|完成|做完)|搞定了/#)
    let bareClock =
      text.contains(#/[0-9一二两三四五六七八九十](?:点|[:：][0-9]{2})/#)
      && !text.contains(#/完|已|刚|过了|了|搞定/#)
    if dto.createdItems.contains(where: {
      $0.kind == .completedLog
        && ($0.content.contains(missed) || $0.content.contains("逾期") || text.contains(missed)
          || overdue || bareClock)
    })
      || ((text.contains(missed) || (overdue && !explicitlyDone) || bareClock)
        && dto.itemUpdates.contains(where: { $0.action == .complete }))
    {
      throw Ask("没有记为完成。要补记逾期待办，请告诉我事项和原定时间。")
    }
    var lines: [String] = []
    var revisions: [UUID: Date] = [:]
    var titles = Set<String>()
    guard Set(items.map(\.id)).count == items.count else { throw Ask() }
    var direct = false
    var expires = now.addingTimeInterval(300)
    var hasSchedule = false

    func title(_ value: String) throws -> String {
      let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !clean.isEmpty, clean.count <= 200, !clean.contains(where: \.isNewline) else {
        throw Ask()
      }
      return clean
    }

    func schedule(_ targetISO: String?, _ reminderISO: String?) throws -> String {
      guard let reminder = NudgeDateParser.parseISO(reminderISO), reminder > now,
        let target = NudgeDateParser.parseISO(targetISO ?? reminderISO), target >= reminder
      else {
        throw Ask("提醒时间缺失、已过或与目标时间冲突。具体希望哪天几点提醒？")
      }
      if target != reminder && !NudgeKernel.deadlineRequested(text) && !text.contains("提前") {
        throw Ask("目标时间和提醒时间不一致。需要准时提醒，还是提前多久提醒？")
      }
      expires = min(expires, reminder)
      hasSchedule = true
      let time = DateResolver.formatDisplayTime(reminder, now: now)
      return target == reminder
        ? "，\(time) 提醒"
        : "，" + DateResolver.deadlineDescription(target: target, reminder: reminder, now: now)
    }

    for creation in dto.createdItems {
      let name = try title(creation.content)
      guard !["待定提醒", "内容待补充", "待定事项", "未指定内容"].contains(where: name.contains) else {
        throw Ask("具体要提醒你做什么？")
      }
      // 图片预览里同名课程可能出现在不同日期。模型提案仍按标题去重。
      let key =
        reviewedImage ? name.lowercased() + "|" + (creation.targetTimeISO ?? "") : name.lowercased()
      guard titles.insert(key).inserted else {
        throw Ask("「\(name)」出现了多次。你想记录一次，还是分成不同的事项？")
      }
      if creation.kind != .scheduledAction
        && (creation.targetTimeISO != nil || creation.reminderTimeISO != nil)
      {
        throw Ask("「\(name)」需要定时提醒吗？如果需要，请告诉我时间。")
      }
      switch creation.kind {
      case .scheduledAction:
        let timing = try schedule(creation.targetTimeISO, creation.reminderTimeISO)
        lines.append("新增「\(name)」\(timing)")
      case .openAction:
        lines.append("新增待办「\(name)」")
        direct = ["记下\(name)", "添加待办\(name)", "新增待办\(name)", "记得\(name)", "帮我记下\(name)"].contains(
          text)
      case .thought:
        lines.append("记录随想「\(name)」")
        direct = text == "记录随想\(name)"
      case .completedLog:
        lines.append("记录已完成「\(name)」")
        direct = ["记录已完成\(name)", "刚\(name)", "刚刚\(name)", "我刚\(name)", "\(name)了"].contains(text)
      }
      if items.contains(where: { $0.status == .active && $0.content == name }) {
        lines[lines.count - 1] += "（已有同名事项）"
        direct = false
      }
    }

    for update in dto.itemUpdates {
      guard let id = UUID(uuidString: update.itemID), revisions[id] == nil,
        let item = items.first(where: { $0.id == id }),
        item.status == .active
          || (update.action == .reschedule
            && (item.status == .dismissed || item.status == .deferred)
            && Calendar.current.isDate(item.updatedAt, inSameDayAs: now))
      else {
        throw Ask("有事项找不到、已处理或收到了冲突操作。你想对哪件事做什么？")
      }
      revisions[id] = item.updatedAt
      let name = try title(item.content)
      guard !titles.contains(name.lowercased()) else {
        throw Ask("「\(name)」既要新增又要修改，你希望保留哪种操作？")
      }
      let sameName = items.filter { $0.status == item.status && $0.content == name }
      var label = "「\(name)」"
      if sameName.count > 1 {
        guard let date = item.targetDate ?? item.reminderDate,
          sameName.filter({ ($0.targetDate ?? $0.reminderDate) == date }).count == 1
        else {
          throw Ask("有多条同名的「\(name)」，我没法区分。能先在今日镜像里选定要处理的那条吗？")
        }
        label += "（原定 \(NudgeDateParser.formatLocalISO(date))）"
      }
      guard
        (update.action == .reschedule
          || (update.newTargetTimeISO == nil && update.newReminderTimeISO == nil)),
        update.action == .updateContent || update.updatedContent == nil
      else { throw Ask() }
      switch update.action {
      case .complete:
        lines.append("标记完成\(label)")
        direct = ["完成\(name)", "\(name)已完成", "\(name)搞定了"].contains(text)
      case .dismiss:
        lines.append("取消\(label)")
        direct = ["取消\(name)", "划掉\(name)"].contains(text)
      case .reschedule:
        let timing = try schedule(update.newTargetTimeISO, update.newReminderTimeISO)
        lines.append((item.status == .active ? "改期" : "恢复并改期") + label + timing)
      case .deferItem:
        lines.append("暂停\(label)的提醒")
      case .updateContent:
        lines.append("把\(label)改名为「\(try title(update.updatedContent ?? ""))」")
      }
      if sameName.count != 1 { direct = false }
    }
    if !hasSchedule && text.contains("提醒") && !dto.createdItems.isEmpty {
      throw Ask("你想什么时候收到提醒？请说具体时间，或说只记待办。")
    }
    let risky = [
      "不", "没", "别", "如果", "可能", "还是", "那个", "这个", "或者", "全部", "所有", "？", "?", "。", "，", "、", "然后",
      "再说",
    ]
    guard !lines.isEmpty else { throw Ask() }
    if !continuesDraft && proposed.itemUpdates.count > 1
      && !["全部", "都", "一起", "两份", "两个", "另一个"].contains(where: input.contains)
    {
      let named = items.filter { revisions[$0.id] != nil && text.contains($0.content) }
      guard named.count == dto.itemUpdates.count else {
        throw Ask("这会同时修改多件事。请具体说一下每件事要怎么处理？")
      }
    }
    return .init(
      proposal: dto, preview: lines.joined(separator: "\n"),
      needsConfirmation: lines.count != 1 || !direct || risky.contains(where: text.contains),
      revisions: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.updatedAt) }),
      expires: expires)
  }

  /// 提案依赖生成时的完整事项集合。新增同名事项也可能让原本唯一的目标产生歧义。
  func isCurrent(in items: [NudgeItem], now: Date = .now) -> Bool {
    now < expires && revisions.count == items.count
      && items.allSatisfy { revisions[$0.id] == $0.updatedAt }
  }
}
