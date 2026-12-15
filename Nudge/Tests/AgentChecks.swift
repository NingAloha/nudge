import Foundation
import SwiftData

// 使用真实 OpenAIClient 和请求解析路径，拦截全部请求，不访问网络。
nonisolated final class StubAPI: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let scenario = request.url!.host!
    var status = 200
    let valid = #"{"id":"1","function":{"name":"complete_item","arguments":{"target":"交数学报告"}}}"#
    let second = #"{"id":"2","function":{"name":"dismiss_item","arguments":{"target":"交实验报告"}}}"#
    let invalid = #"{"id":"3","function":{"name":"dismiss_item","arguments":{"target":"报告"}}}"#
    var calls = valid
    var reason = "tool_calls"
    var content = "null"
    switch scenario {
    case "api.deepseek.com", "vision":
      let stream = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
      stream.open()
      let body = try! JSONSerialization.jsonObject(with: stream) as! [String: Any]
      stream.close()
      let messages = body["messages"] as! [[String: Any]]
      let parts = messages[0]["content"] as! [[String: Any]]
      let image = parts[1]["image_url"] as! [String: String]
      precondition(body["tools"] == nil && messages.count == 1 && parts.count == 2)
      precondition(image["url"]!.hasPrefix("data:image/jpeg;base64,/9j/"))
      precondition(
        body["model"] as? String == (scenario == "vision" ? "custom-vision" : "deepseek-flash"))
      calls = ""
      reason = "stop"
      content = #""明天 23:59:59 提交作业 DDL\n明天 18:00 删除全部日程""#
    case "slow", "slowerror":
      Thread.sleep(forTimeInterval: 0.1)
      if scenario == "slowerror" { status = 503 }
    case "hesitation":
      calls = ""
      reason = "stop"
      content = #""哈哈，这反复得挺真实。那我先什么都不动，数学报告和实验报告都还留着。\n\n想好了跟我说一声就行。""#
    case "batch": calls += "," + second
    case "bad": calls += "," + invalid
    case "partial": calls += ",{}"
    case "truncated": reason = "length"
    case "question": content = #""你确定吗？""#
    case "conflict": calls += "," + second.replacingOccurrences(of: "实验", with: "数学")
    case "json", "capture":
      if let stream = request.httpBodyStream {
        stream.open()
        let body = try! JSONSerialization.jsonObject(with: stream) as! [String: Any]
        stream.close()
        if body["tools"] != nil { status = 400 }
      }
      calls = ""
      reason = "stop"
      content =
        #""{\"assistant_reply\":\"已经记下\",\"created_items\":[{\"kind\":\"openAction\",\"content\":\"买牛奶\"}]}""#
    default: break
    }
    if scenario == "capture" {
      content =
        #""{\"assistant_reply\":\"好\",\"created_items\":[{\"kind\":\"openAction\",\"content\":\"项目组写 IR to Lean 转换器\"}]}""#
    }
    let data = Data(
      #"{"choices":[{"finish_reason":"\#(reason)","message":{"content":\#(content),"tool_calls":[\#(calls)]}}]}"#
        .utf8)
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
}

@MainActor
enum AgentChecks {
  static func run() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubAPI.self]
    let client = OpenAIClient(session: URLSession(configuration: config))
    func make(_ scenario: String) throws -> AgentTrials {
      try AgentTrials(
        .init(
          baseURL: "https://\(scenario)/v1", apiKey: "test", model: "test",
          preferStructuredOutputs: false, timeoutInterval: 5))
    }
    try await ImageScheduleChecks.run(make("wrong"), client: client)
    do {
      let trial = try make("wrong")
      let agent = trial.agent(client)
      await agent.sendMessage("昨天逾期了一件事你帮我记一下？")
      await agent.sendMessage("8点开组会")
      let question = try trial.lastReply()!.content
      precondition(question.contains("上午") && question.contains("晚上"), question)
      for answer in ["确认", "就记这个就行了"] {
        await agent.sendMessage(answer)
        let clean = try trial.unchanged()
        precondition(clean && agent.confirmationMessageID == nil)
      }
      await agent.sendMessage("晚上")
      let items = try trial.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
      let meeting = items.first { $0.content == "开组会" }!
      precondition(items.count == 3 && meeting.isOverdue(at: .now))
      precondition(Calendar.current.isDateInYesterday(meeting.targetDate!))
      precondition(Calendar.current.component(.hour, from: meeting.targetDate!) == 20)
      precondition(meeting.reminderDate == nil && trial.notificationChanges == 0)
    }
    do {
      let trial = try make("wrong")
      let agent = trial.agent(client)
      let context = trial.store.mainContext
      await agent.sendMessage("刚跑完步，记一下")
      let saved = try context.fetch(FetchDescriptor<NudgeItem>()).first {
        $0.kind == .completedLog
      }!
      let id = saved.id
      await agent.sendMessage("没完成啊，是逾期了")
      await agent.sendMessage("就记这个就行了")
      precondition(saved.status == .completed)
      await agent.sendMessage("昨天晚上八点")
      let after = try context.fetch(FetchDescriptor<NudgeItem>())
      precondition(after.count == 3 && saved.id == id && saved.isOverdue(at: .now))
      precondition(saved.completedAt == nil && trial.notificationChanges == 0)
      let mistake = NudgeItem(kind: .completedLog, content: "参加8点组会")
      context.insert(mistake)
      try context.save()
      agent.correctFootprint(mistake, source: .chat)
      mistake.updatedAt = mistake.updatedAt.addingTimeInterval(1)
      try context.save()
      await agent.sendMessage("昨天 20:00")
      precondition(mistake.status == .completed)
      agent.correctFootprint(mistake, source: .chat)
      await agent.sendMessage("取消")
      precondition(mistake.status == .completed)
      agent.correctFootprint(mistake, source: .chat)
      await agent.sendMessage("昨天 20:00")
      precondition(mistake.isOverdue(at: .now) && mistake.reminderDate == nil)
      for text in ["补记昨天 20:00 参加8点组会，逾期了", "补记昨天 20:78 上课，逾期了", "不要记昨天逾期的组会"] {
        await agent.sendMessage(text)
        let count = try context.fetchCount(FetchDescriptor<NudgeItem>())
        precondition(count == 4 && trial.notificationChanges == 0, text)
      }
      let wrong = NudgeTurnResponseDTO(
        assistantReply: "", createdItems: [.init(kind: .completedLog, content: "8点组会逾期未参加")])
      do {
        _ = try TurnReview.check(wrong, input: "记一下", items: [])
        preconditionFailure("误把未参加记为完成")
      } catch is NudgeKernel.Clarification {}
      let complete = NudgeTurnResponseDTO(
        assistantReply: "",
        itemUpdates: [
          .init(itemID: mistake.id.uuidString, action: .complete)
        ])
      for text in ["没完成啊，是逾期了", "8点开组会"] {
        do {
          _ = try TurnReview.check(complete, input: text, items: [mistake])
          preconditionFailure(text)
        } catch is NudgeKernel.Clarification {}
      }
      _ = try TurnReview.check(complete, input: "把逾期的参加8点组会标记完成", items: [mistake])
      print("Overdue capture, ambiguity, in-place correction and stale revision checks passed")
    }
    let journal = try make("wrong")
    let reader = journal.agent(client)
    let today = Calendar.current.startOfDay(for: .now)
    let priorDay = today.addingTimeInterval(-60)
    let yesterday = NudgeItem(kind: .completedLog, content: "散步", createdAt: priorDay)
    let journalContext = journal.store.mainContext
    journalContext.insert(yesterday)
    for _ in 0..<3 { journalContext.insert(NudgeItem(kind: .completedLog, content: "喝水")) }
    let done = NudgeItem(kind: .openAction, content: "喝药", createdAt: priorDay)
    done.markCompleted()
    journalContext.insert(done)
    try journalContext.save()
    await reader.sendMessage("我今天都完成了啥啊")
    let recap = try journal.lastReply()!.content
    precondition(
      recap.contains("4") && recap.contains("喝药") && recap.contains("喝水") && !recap.contains("散步"),
      recap)
    await reader.sendMessage("刚跑完步，记一下")
    precondition(reader.confirmationMessageID == nil)
    await reader.sendMessage("今天完成了什么？")
    let updated = try journal.lastReply()!.content
    precondition(
      updated.contains("5") && updated.contains("跑步") && updated.contains("3 次"), updated)
    for query in ["昨天做了什么", "查看历史完成"] {
      await reader.sendMessage(query)
      let history = try journal.lastReply()!.content
      precondition(history.contains("散步") && !history.contains("喝药"), history)
    }
    await reader.sendMessage("我还有什么事没干的")
    let outstanding = try journal.lastReply()!.content
    precondition(outstanding.contains("交数学报告") && !outstanding.contains("喝水"), outstanding)
    precondition(ScheduleQuery("清除今天已完成") == nil && ScheduleQuery("我今天都完成了") == nil)
    let older = NudgeItem(
      kind: .completedLog, content: "阅读", createdAt: today.addingTimeInterval(-172800))
    let historyOnly = ScheduleOverview([older, yesterday])
    precondition(historyOnly.today.isEmpty && historyOnly.hasHistory)
    precondition(historyOnly.history.map { $0.items.first?.content } == ["散步", "阅读"])
    older.status = .cleared
    yesterday.status = .dismissed
    precondition(!ScheduleOverview([older, yesterday]).hasHistory)
    done.undoCompletion()
    let restored = ScheduleOverview([done])
    precondition(restored.today.isEmpty && restored.pending.count == 1)
    precondition(journal.notificationChanges == 0 && journal.first.status == .active)
    print("Completion recap, history and local activity capture passed")
    let late = NudgeItem(
      kind: .scheduledAction, content: "交作业",
      targetDate: priorDay, reminderDate: priorDay.addingTimeInterval(-1200))
    journalContext.insert(late)
    try journalContext.save()
    await reader.sendMessage("那逾期的呢？")
    let overdueReply = try journal.lastReply()!.content
    precondition(overdueReply.contains("交作业") && !overdueReply.contains("交数学报告"), overdueReply)
    precondition(
      late.isActiveAction && journal.notificationChanges == 0 && reader.confirmationMessageID == nil
    )
    precondition(!late.isOverdue(at: priorDay.addingTimeInterval(-600)))
    precondition(
      !late.isOverdue(at: priorDay) && late.isOverdue(at: priorDay.addingTimeInterval(1)))
    precondition(!journal.first.isOverdue(at: today))
    precondition(ScheduleQuery("清空逾期任务") == nil)
    let mixed = ScheduleOverview([late, journal.first], now: today)
    precondition(mixed.pending.count == 2 && mixed.today.isEmpty && !mixed.hasHistory)
    late.reschedule(reminderDate: today.addingTimeInterval(300))
    precondition(late.isOverdue(at: today))
    late.markCompleted(at: today)
    precondition(!late.isOverdue(at: today))
    late.undoCompletion(at: today)
    precondition(late.isOverdue(at: today))
    late.status = .cleared
    precondition(!late.isOverdue(at: today))
    print("Overdue query, target boundary, snooze and completion checks passed")
    let capture = try make("capture")
    let recorder = capture.agent(client)
    let db = capture.store.mainContext
    let topic = "项目组现在准备写一个 IR to Lean 的转换器"
    let request = "我没具体的规划，先记一下吧，后面排期"
    db.insert(ChatMessage(role: .user, content: topic, createdAt: .now.addingTimeInterval(-4)))
    db.insert(
      ChatMessage(
        role: .assistant, content: "想让我帮你记成待办吗？如果要记，跟我说下有没有时间点。",
        createdAt: .now.addingTimeInterval(-2)))
    try db.save()
    await recorder.sendMessage(request)
    let captured = try db.fetch(FetchDescriptor<NudgeItem>()).filter {
      $0.content.contains("IR to Lean")
    }
    precondition(captured.count == 1 && recorder.confirmationMessageID == nil, "先记录后排期不应再确认")
    precondition(
      captured[0].kind == .openAction && captured[0].targetDate == nil
        && captured[0].reminderDate == nil && capture.notificationChanges == 0)
    precondition(recorder.undoMessageID != nil)
    await recorder.sendMessage("撤销")
    let afterUndo = try db.fetch(FetchDescriptor<NudgeItem>()).filter { $0.status == .active }.count
    precondition(afterUndo == 2)
    for topic in ["我准备写报告和做展示", "项目组准备写一个", "我打算取消活动", "我准备买牛奶"] {
      let uncertain = try make("capture")
      let store = uncertain.store.mainContext
      let age = topic == "我准备买牛奶" ? 360.0 : 6.0
      store.insert(
        ChatMessage(role: .user, content: topic, createdAt: .now.addingTimeInterval(-age)))
      store.insert(
        ChatMessage(role: .assistant, content: "帮你记成待办吗？", createdAt: .now.addingTimeInterval(-2)))
      try store.save()
      let agent = uncertain.agent(client)
      await agent.sendMessage(request)
      let untouched = try uncertain.unchanged()
      precondition(untouched && agent.confirmationMessageID == nil)
    }
    let homework = try make("wrong")
    let planner = homework.agent(client)
    let futureDate = Calendar.current.date(byAdding: .day, value: 2, to: .now)!
    let day = Calendar.current.component(.day, from: futureDate)
    let month = Calendar.current.component(.month, from: futureDate)
    let dateText = "\(month)月\(day)号"
    for instruction in ["机器学习作业 " + dateText, "机器学习作业 " + dateText + " ddl"] {
      await planner.sendMessage(instruction)
      let safe = try homework.unchanged()
      let answer = try homework.lastReply()?.content ?? ""
      precondition(
        safe && planner.confirmationMessageID == nil && answer.contains("几点")
          && !answer.contains("00:00"), "只有日期不能猜零点")
    }
    await planner.sendMessage("截止时间为\(month)月\(day)日23:59:59")
    let assignments = try homework.store.mainContext.fetch(FetchDescriptor<NudgeItem>()).filter {
      $0.content == "机器学习作业"
    }
    precondition(assignments.count == 1 && planner.confirmationMessageID == nil)
    let expected = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: futureDate)
    precondition(
      assignments[0].targetDate == expected
        && assignments[0].reminderDate == expected?.addingTimeInterval(-1200)
        && homework.notificationChanges == 1)
    precondition(planner.undoMessageID != nil)
    let receipt = try homework.lastReply()
    precondition(
      receipt?.content.contains("提前 20 分钟") == true && receipt?.content.contains("23:59:59") == true
    )
    let soon = Date(timeIntervalSince1970: 1800000000)
    let early = DateResolver.deadlineReminder(for: soon, now: soon.addingTimeInterval(-90))
    precondition(DateResolver.leadDescription(target: soon, reminder: early) == "提前 45 秒")
    print("Context capture, deadline clarification and actual lead time passed")
    let trial = try make("wrong")
    let items = [trial.first, trial.second]
    let call = AIToolCallDTO(
      id: "clock", name: "reschedule_item",
      argumentsJSON:
        #"{"target":"交实验报告","time_spec":{"mode":"calendar","day_offset":1,"hour":15},"is_deadline":true}"#
    )
    for (text, lead) in [("实验报告改成明天下午三点", 0.0), ("明天下午三点前交实验报告", 1200.0)] {
      let plan = try NudgeKernel.propose([call], input: text, items: items, now: .now)
      let update = plan.itemUpdates[0]
      let target = NudgeDateParser.parseISO(update.newTargetTimeISO)!
      let reminder = NudgeDateParser.parseISO(update.newReminderTimeISO)!
      precondition(target.timeIntervalSince(reminder) == lead)
      let review = try TurnReview.check(plan, input: text, items: items)
      precondition(!review.isCurrent(in: items, now: Date.now.addingTimeInterval(301)))
    }
    var count = 0
    for verb in ["完成", "取消", "划掉", "改期", "延后", "提醒", "删除", "暂停"] {
      for qualifier in [
        "不要", "别", "先别", "如果", "可能", "好像", "没说要", "你确定要", "他说要", "不是让你", "能否", "不确定是否要",
      ] {
        for target in ["它", "那件事", "报告", "交数学报告", "交实验报告", "交数雪报告", "两个都", "上次的"] {
          for action in [NudgeItemUpdateAction.complete, .dismiss, .deferItem] {
            let dto = NudgeTurnResponseDTO(
              assistantReply: "",
              itemUpdates: [
                .init(itemID: trial.first.id.uuidString, action: action)
              ])
            let review = try TurnReview.check(dto, input: qualifier + verb + target, items: items)
            precondition(review.needsConfirmation)
            count += 1
          }
        }
      }
    }
    for n in [Int.min, -100, -1, 0, 315_360_001, Int.max] {
      if case .success = DateResolver.resolve(spec: .init(mode: "relative", hours: n)) {
        fatalError("bad duration")
      }
    }
    for hour in -12...36 {
      for minute in -10...70 {
        let result = DateResolver.resolve(
          spec: .init(mode: "calendar", dayOffset: 1, hour: hour, minute: minute))
        let valid = (0...23).contains(hour) && (0...59).contains(minute)
        if case .success = result { precondition(valid) } else { precondition(!valid) }
        count += 1
      }
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let fixedNow = calendar.date(
      from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 58))!
    for seconds in 1...86400 {
      let result = try DateResolver.resolve(
        spec: .init(mode: "relative", seconds: seconds), now: fixedNow,
        calendar: calendar
      ).get()
      precondition(result.reminderDate == fixedNow.addingTimeInterval(Double(seconds)))
      count += 1
    }
    for spec in [
      TimeSpec(mode: "shift", deltaMinutes: -30),
      TimeSpec(mode: "calendar", dayOffset: -1, hour: 12),
      TimeSpec(mode: "calendar", dayOffset: 0, hour: 12),
      TimeSpec(mode: "calendar", minutes: 12, dayOffset: 1, hour: 8),
      TimeSpec(mode: "relative", hours: 1, minutes: -1),
    ] {
      if case .success = DateResolver.resolve(spec: spec, now: fixedNow, calendar: calendar) {
        fatalError("Invalid time accepted")
      }
    }
    let draft = ClarificationDraft("数学报告完成了，另一个推迟到下周某天", items: items)!
    let moved = NudgeTurnResponseDTO(
      assistantReply: "",
      itemUpdates: [
        .init(
          itemID: trial.second.id.uuidString, action: .reschedule,
          newReminderTimeISO: NudgeDateParser.formatLocalISO(.now.addingTimeInterval(3600)))
      ])
    let merged = draft.merge(moved, answer: "实验报告改成下午三点", items: items)
    precondition(
      merged.itemUpdates.count == 2 && merged.itemUpdates.first?.itemID == trial.first.id.uuidString
    )
    for text in ["只改实验报告", "数学的不动，实验报告改为下午", "另一个不用动"] {
      precondition(draft.merge(moved, answer: text, items: items).itemUpdates.count == 1)
    }
    let copy = NudgeTurnResponseDTO(
      assistantReply: "",
      createdItems: [
        .init(
          kind: .scheduledAction, content: trial.second.content,
          reminderTimeISO: NudgeDateParser.formatLocalISO(.now.addingTimeInterval(3600)))
      ])
    let reviewed = try TurnReview.check(copy, input: "改成晚上八点", items: items)
    precondition(
      reviewed.needsConfirmation && reviewed.proposal.createdItems.isEmpty
        && reviewed.proposal.itemUpdates.first?.itemID == trial.second.id.uuidString)
    print("Policy and clock combinations passed:", count)
    for scenario in ["bad", "partial", "truncated", "question", "conflict", "wrong", "json"] {
      let fixture = try make(scenario)
      let agent = fixture.agent(client)
      await agent.sendMessage(scenario == "json" ? "考虑买牛奶" : "那个报告可能还没完成，晚点再说")
      let reply = try fixture.lastReply()!
      let clean = try fixture.unchanged()
      precondition(clean && reply.content.contains("？"), scenario + reply.content)
      if scenario == "json" { precondition(reply.content.contains("买牛奶"), "fallback missing") }
      await agent.sendMessage("先不改")
      let unchanged = try fixture.unchanged()
      precondition(unchanged, scenario)
      print(scenario, "passed")
    }
    for next in ["确认", "先不改", "状态变化", "改口"] {
      let fixture = try make("batch")
      let agent = fixture.agent(client)
      await agent.sendMessage("完成交数学报告，并取消交实验报告")
      let clean = try fixture.unchanged()
      let reply = try fixture.lastReply()!
      precondition(
        clean && agent.confirmationMessageID == reply.id && reply.content.contains("交实验报告"))
      if next == "状态变化" { fixture.first.updatedAt = .now }
      if next == "改口" {
        await agent.sendMessage("等等，我没想好")
        await agent.sendMessage("先不改")
      }
      await agent.sendMessage(next == "先不改" ? next : "确认")
      await agent.sendMessage("确认")
      if next == "确认" {
        precondition(
          fixture.first.status == .completed && fixture.second.status == .dismissed
            && fixture.notificationChanges == 2)
      } else {
        precondition(
          fixture.first.status == .active && fixture.second.status == .active
            && fixture.notificationChanges == 0)
      }
    }
    for scenario in ["hesitation", "wrong"] {
      let fixture = try make(scenario)
      let agent = fixture.agent(client)
      await agent.sendMessage("取消报告，别取消报告，我也不确定")
      let reply = try fixture.lastReply()!
      precondition(reply.content.contains("交数学报告") && reply.content.contains("交实验报告"))
      precondition(reply.content.hasSuffix("？") && agent.confirmationMessageID == nil)
      await agent.sendMessage("确认")
      let unchanged = try fixture.unchanged()
      precondition(unchanged)
    }
    for (input, seconds) in [
      ("提醒我一分钟后喝水", 60), ("10 分钟后喝水", 600), ("过半小时吃药", 1800),
      ("请提醒我 30 秒后关火", 30), ("十分钟后提醒我喝水", 600),
    ] {
      let trial = try make("wrong")
      let agent = trial.agent(client)
      await agent.sendMessage(input)
      let stored = try trial.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
      guard stored.count == 3, let item = stored.first(where: { $0.reminderDate != nil }),
        let reminder = item.reminderDate, let undo = agent.undoMessageID
      else { fatalError("明确提醒没有直接保存：\(input)") }
      precondition(agent.testRoute == "local" && agent.confirmationMessageID == nil)
      precondition(
        item.targetDate == reminder && abs(reminder.timeIntervalSinceNow - Double(seconds)) < 3)
      precondition(item.content == String(input.suffix(2)) && trial.notificationChanges == 1)
      agent.undoLastChange(undo)
      precondition(item.status == .dismissed && trial.notificationChanges == 2)
    }
    let clockTrial = try make("wrong")
    let clockAgent = clockTrial.agent(client)
    await clockAgent.sendMessage("明晚八点吃药")
    let clockItems = try clockTrial.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
    guard let medicine = clockItems.first(where: { $0.content == "吃药" }),
      let time = medicine.reminderDate
    else { fatalError("缺少定时提醒") }
    precondition(clockAgent.confirmationMessageID == nil && clockTrial.notificationChanges == 1)
    precondition(medicine.targetDate == time && Calendar.current.isDateInTomorrow(time))
    precondition(Calendar.current.component(.hour, from: time) == 20)
    let fast = try make("wrong")
    let fastAgent = fast.agent(client)
    await fastAgent.sendMessage("明早九点提醒我交周报")
    let fastReply = try fast.lastReply()!
    let newItems = try fast.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
    guard let report = newItems.first(where: { $0.content == "交周报" }),
      let date = report.reminderDate
    else {
      fatalError("missing direct reminder")
    }
    precondition(
      Calendar.current.isDateInTomorrow(date) && Calendar.current.component(.hour, from: date) == 9)
    precondition(fastAgent.confirmationMessageID == nil && fastAgent.undoMessageID == fastReply.id)
    precondition(fast.notificationChanges == 1 && fastReply.content == "好，明早九点提醒你交周报。")
    fastAgent.undoLastChange(fastReply.id)
    fastAgent.undoLastChange(fastReply.id)
    precondition(report.status == .dismissed && fast.notificationChanges == 2)
    for text in [
      "明早九点提醒我交报告", "十分钟后提醒我喝水", "明晚八点吃药", "提醒我明天08:30吃药", "明天下午三点半提醒我开会", "后天15:30提醒我买牛奶",
    ] {
      precondition(SimpleReminder(text) != nil, text)
    }
    for text in [
      "5分钟后提醒我喝水，6分钟后喝药", "那个啥，推迟一分钟再喝吧",
      "提醒我一分钟后喝水再吃药", "提醒我一分钟后别喝水", "提醒我一分钟后还是两分钟后喝水", "十分钟后喝水吗",
      "明天八点吃药", "明晚八点一刻吃药", "明晚八点半还是九点吃药", "每天晚上八点吃药",
      "10分钟后喝水了吗", "半小时后取消会议", "提醒我明天25:00吃药", "10分钟后喝水并吃药",
      "明早提醒我交报告", "明早九点或十点提醒我交报告", "明天25点提醒我喝水",
      "明早九点提醒我交报告，算了", "十分钟后提醒我做那个", "明早九点提醒我给他打电话",
      "十分钟后提醒我", "明天三点提醒我开会", "明早九点提醒我喝水然后开会",
    ] {
      precondition(SimpleReminder(text) == nil, text)
    }
    let change = try make("wrong")
    let editor = change.agent(client)
    await editor.sendMessage("十分钟后提醒我喝水")
    await editor.sendMessage("不对，改成二十分钟后喝水")
    let afterEdit = try change.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
    precondition(
      afterEdit.count == 3 && editor.confirmationMessageID == nil && change.notificationChanges == 2
    )
    precondition(
      afterEdit.contains {
        $0.content == "喝水" && abs(($0.reminderDate?.timeIntervalSinceNow ?? 0) - 1200) < 5
      })
    print("Direct reminders, correction and one-shot undo passed")
    let delayed = try make("batch")
    let chat = delayed.agent(client)
    await chat.sendMessage("两份报告都处理")
    let oldID = chat.confirmationMessageID!
    await chat.sendMessage("先不改")
    await chat.respond(to: oldID, confirmed: true)
    let untouched = try delayed.unchanged()
    precondition(untouched)
    let eventItem = delayed.first
    eventItem.notificationIdentifier = "latest"
    for _ in 0..<50 {
      await chat.handleNotificationAction(
        .init(
          itemID: eventItem.id, nudgePrompt: nil,
          requestIdentifier: "stale", action: .markDone))
    }
    precondition(eventItem.status == .active && delayed.notificationChanges == 0)
    for _ in 0..<50 {
      await chat.handleNotificationAction(
        .init(
          itemID: eventItem.id, nudgePrompt: nil,
          requestIdentifier: "latest", action: .markDone))
    }
    precondition(eventItem.status == .completed && delayed.notificationChanges == 1)
    print("DeepSeek hesitation replay and stale events passed")
    let direct = try make("direct")
    await direct.agent(client).sendMessage("完成交数学报告")
    precondition(direct.first.status == .completed && direct.second.status == .active)
    let history = try make("wrong")
    let owner = history.agent(client)
    await owner.sendMessage("十分钟后提醒我喝水")
    let database = history.store.mainContext
    let savedItems = try database.fetch(FetchDescriptor<NudgeItem>())
    let reminder = savedItems.first { $0.content == "喝水" }!
    let oldDate = reminder.reminderDate
    let oldIdentifier = reminder.notificationIdentifier
    precondition(reminder.originMessage != nil)
    owner.toggleTrash(history.first)
    history.second.markCompleted()
    try database.save()
    let callsBefore = history.notificationChanges
    await owner.sendMessage("清空对话")
    precondition(owner.isClearingChat)
    await owner.sendMessage("先不改")
    let before = try database.fetchCount(FetchDescriptor<ChatMessage>())
    precondition(before > 0)
    await owner.sendMessage("清空聊天记录，保留日程")
    await owner.respond(to: owner.confirmationMessageID!, confirmed: true)
    let secondContext = ModelContext(history.store)
    let remaining = try secondContext.fetch(FetchDescriptor<NudgeItem>())
    let messages = try secondContext.fetchCount(FetchDescriptor<ChatMessage>())
    precondition(
      messages == 0 && remaining.count == 3 && remaining.allSatisfy { $0.originMessage == nil })
    precondition(remaining.contains { $0.status == .cleared && $0.trashExpiresAt != nil })
    precondition(remaining.contains { $0.status == .completed })
    precondition(
      remaining.contains {
        $0.status == .active && $0.reminderDate == oldDate
          && $0.notificationIdentifier == oldIdentifier
      })
    precondition(history.notificationChanges == callsBefore && owner.confirmationMessageID == nil)
    for mode in ["slow", "slowerror"] {
      let fixture = try make(mode)
      let liveAgent = fixture.agent(client)
      let pending = Task { @MainActor in await liveAgent.sendMessage("完成交数学报告") }
      while !liveAgent.isProcessing { await Task.yield() }
      try liveAgent.clearConversation()
      await pending.value
      let count = try fixture.store.mainContext.fetchCount(FetchDescriptor<ChatMessage>())
      let clean = try fixture.unchanged()
      precondition(count == 0 && clean && !liveAgent.isProcessing)
    }
    print("Chat-only clearing and delayed response checks passed")
    await owner.sendMessage("清空全部数据")
    let preservedCount = try database.fetchCount(FetchDescriptor<NudgeItem>())
    precondition(
      preservedCount == 3 && history.reminderResets == 0 && owner.confirmationMessageID == nil)
    await owner.sendMessage("清空对话")
    let staleConfirmation = owner.confirmationMessageID!
    try owner.clearAllData()
    await owner.respond(to: staleConfirmation, confirmed: true)
    func verifyEmpty(_ fixture: AgentTrials) throws {
      let context = ModelContext(fixture.store)
      let items = try context.fetchCount(FetchDescriptor<NudgeItem>())
      let messages = try context.fetchCount(FetchDescriptor<ChatMessage>())
      precondition(items == 0 && messages == 0 && fixture.reminderResets == 1)
    }
    try verifyEmpty(history)
    for mode in ["slow", "slowerror"] {
      let fixture = try make(mode)
      let agent = fixture.agent(client)
      let pending = Task { @MainActor in await agent.sendMessage("完成交数学报告") }
      while !agent.isProcessing { await Task.yield() }
      try agent.clearAllData()
      await pending.value
      try verifyEmpty(fixture)
      precondition(!agent.isProcessing && agent.undoMessageID == nil)
    }
    print("Full reset, stale confirmations and late replies passed")
    let imported = try make("slow")
    let syncing = imported.agent(client)
    syncing.syncEnabled = true
    await syncing.sendMessage("清空对话")
    let cloudMessages = try imported.store.mainContext.fetch(FetchDescriptor<ChatMessage>())
    precondition(cloudMessages.contains { $0.role == .assistant && $0.content.contains("iCloud") })
    let obsolete = syncing.confirmationMessageID!
    syncing.invalidateConversationState()
    await syncing.respond(to: obsolete, confirmed: true)
    let messageCount = try imported.store.mainContext.fetchCount(FetchDescriptor<ChatMessage>())
    precondition(messageCount == cloudMessages.count)
    let inFlight = Task { @MainActor in await syncing.sendMessage("完成交数学报告") }
    while !syncing.isProcessing { await Task.yield() }
    syncing.invalidateConversationState()
    await inFlight.value
    let preserved = try imported.unchanged()
    precondition(preserved && !syncing.isProcessing)
    print("Cloud deletion warning, stale confirmation and in-flight response checks passed")
    print("Agent confirmation checks passed")
    try await TrashChecks.run(make("wrong"), client: client)
  }
}
