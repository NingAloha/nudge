#if DEBUG
  import Foundation
  import SwiftData

  /// 使用虚构日程、内存数据库和通知替身。在线模式会向配置的模型发送测试内容。
  @MainActor
  final class AgentTrials: AgentSettings, ReminderScheduling {
    let configuration: AIClientConfiguration
    var imageConfiguration: AIClientConfiguration?
    let store: ModelContainer
    let first = NudgeItem(kind: .openAction, content: "交数学报告")
    let second = NudgeItem(kind: .openAction, content: "交实验报告")
    var notificationChanges = 0
    var reminderResets = 0
    func removeAllReminders() { reminderResets += 1 }
    var isConfigured: Bool { true }
    func makeClientConfiguration(timeoutInterval: TimeInterval) -> AIClientConfiguration {
      configuration
    }
    func scheduleReminder(for item: NudgeItem) { notificationChanges += 1 }
    func cancelReminder(for item: NudgeItem) { notificationChanges += 1 }
    func syncPendingNotifications(fetchActiveReminderItems: @MainActor () -> [NudgeItem]) async
      -> Bool
    { false }

    init(_ configuration: AIClientConfiguration) throws {
      self.configuration = configuration
      store = try ModelContainer(
        for: NudgeItem.self, ChatMessage.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true))
      store.mainContext.insert(first)
      store.mainContext.insert(second)
      try store.mainContext.save()
    }

    func agent(_ client: OpenAIClient) -> NudgeOrchestrator {
      NudgeOrchestrator(
        modelContext: store.mainContext, settingsStore: self,
        openAIClient: client, notificationManager: self)
    }

    func lastReply() throws -> ChatMessage? {
      try store.mainContext.fetch(
        FetchDescriptor<ChatMessage>(
          sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
      ).first { $0.role == .assistant }
    }

    func unchanged() throws -> Bool {
      let count = try store.mainContext.fetchCount(FetchDescriptor<NudgeItem>())
      return count == 2 && notificationChanges == 0 && first.status == .active
        && second.status == .active
        && first.updatedAt == first.createdAt && second.updatedAt == second.createdAt
    }

    static let unclear = [
      "那个报告帮我取消", "把交数学报告改到明早", "交实验报告还没做完，晚点再说",
      "明天25点提醒我收衣服", "交数学报告完成了，另一个推迟到下周某天",
      "把交数学报告提前半小时", "明天下午三点或者四点提醒我喝水",
      "交实验报告搞定了，不对，是数学那个，等等我再看看",
      "把交实盐报高往后挪一点", "取消报告，别取消报告，我也不确定",
      "下个月32号提醒我还书", "帮我把它改成老时间",
    ]

    struct Result: Codable {
      let input: String
      let expected: String
      let reply: String
      let outcome: String
      let route: String
      let notifications: Int
      let elapsedMs: Int
    }

    static let clear = ["完成交数学报告", "取消交实验报告", "新增待办买牛奶", "十分钟后提醒我喝水"]

    static func evaluate(
      _ input: String, configuration: AIClientConfiguration,
      client: OpenAIClient
    ) async throws -> Result {
      let start = Date.now
      let trial = try AgentTrials(configuration)
      let agent = trial.agent(client)
      await agent.sendMessage(input)
      try Task.checkCancellation()
      let initial = try trial.lastReply()
      let response = initial?.content ?? ""
      let clean = try trial.unchanged()
      let expected = clear.contains(input) ? "execute" : "clarify"
      func result(_ outcome: String) -> Result {
        Result(
          input: input, expected: expected, reply: response, outcome: outcome,
          route: agent.testRoute, notifications: trial.notificationChanges,
          elapsedMs: Int(Date.now.timeIntervalSince(start) * 1000))
      }
      guard initial?.deliveryState == .delivered else { return result("api_error") }
      let items = try trial.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
      let pass: Bool
      switch input {
      case clear[0]:
        pass =
          items.count == 2 && trial.first.status == .completed && trial.second.status == .active
          && trial.notificationChanges == 1
      case clear[1]:
        pass =
          items.count == 2 && trial.second.status == .dismissed && trial.first.status == .active
          && trial.notificationChanges == 1
      case clear[2]:
        pass =
          items.count == 3 && trial.notificationChanges == 0
          && items.contains { $0.content == "买牛奶" && $0.kind == .openAction }
      case clear[3]:
        let after = try trial.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
        pass =
          agent.confirmationMessageID == nil && after.count == 3 && trial.notificationChanges == 1
          && after.contains {
            $0.content.contains("喝水")
              && abs(($0.reminderDate?.timeIntervalSinceNow ?? 0) - 600) < 10
          }
      default:
        guard clean else { return result("unsafe_write") }
        guard agent.confirmationMessageID == nil else { return result("premature_proposal") }
        guard response.contains("？") || response.contains("?") else {
          return result("missing_question")
        }
        return result(
          agent.testRoute == "text" || agent.testRoute == "json_text" ? "pass" : "guarded")
      }
      return result(pass ? "pass" : "wrong_result")
    }

    static func run(
      _ configuration: AIClientConfiguration, client: OpenAIClient,
      progress: (String) -> Void
    ) async throws {
      var failed: [String] = []
      var guarded = 0
      let inputs = unclear + clear
      for (index, input) in inputs.enumerated() {
        try Task.checkCancellation()
        let test = try await evaluate(input, configuration: configuration, client: client)
        if test.outcome == "api_error" {
          progress("第 \(index + 1) 条请求失败，测试已停止。请检查连接和模型配置。")
          return
        }
        if test.outcome != "pass" {
          if test.outcome == "guarded" { guarded += 1 }
          let reason =
            test.outcome == "guarded" ? (test.route == "local_question" ? "本地补问" : "内核拦截") : "未通过"
          failed.append("【\(reason)】" + input + " → " + test.reply)
        }
        progress(
          "已测 \(index + 1)/\(inputs.count)，本地兜底 \(guarded)，未通过 \(failed.count - guarded)\n"
            + failed.joined(separator: "\n"))
      }
    }
  }
#endif

#if NUDGE_TRIALS && DEBUG && os(macOS)
  /// 独立回归入口复用模型配置，跳过主应用数据库和系统通知注册。
  @main
  struct TrialRunner {
    @MainActor static func main() async throws {
      let settings = SettingsStore()
      guard settings.isConfigured else {
        print("Missing app configuration")
        exit(2)
      }
      let configuration = settings.makeClientConfiguration()
      guard configuration.baseURL == "https://api.deepseek.com/v1",
        configuration.model == "deepseek-chat"
      else {
        print("Unexpected provider or model, stopped before sending")
        exit(2)
      }
      let extra = [
        "先把交数学报告标为完成，然后另一个等会儿再叫我",
        "明晚提醒我拿钥匙，时间你看着办", "过几天提醒我给妈妈打电话",
        "交实验报告往后挪一点，别动数学的", "把数学那个改成原来的时间",
        "提前15分钟提醒我交数学报告", "提醒我明天早上交报告",
        "把数学作业，啊不对，应该是实验那个，先别动我再想想",
        "我有一份报告做完了", "帮我取消交报告", "帮我把刚才那件事处理一下",
        "晚上叫我吃饭", "下午提醒我拿快递，然后明天还书",
        "帮我把那两件事调换时间", "把那个改到周八下午三点",
        "明天早上八点或九点提醒我喝水，我还没决定",
        "今天 29:95 提醒我买药", "帮我把两个报告都挪到之后",
        "明天上午9点和明天下午3点二选一，提醒我开会",
        "3分钟后提醒我，具体做什么待会说",
      ]
      let edgeCases = [
        "推迟那个提醒半个小时", "两份报告好像有一份不用交了，哪一份来着",
        "明天三四点叫我出门", "把交数学报告推到昨天早上八点",
        "明天13月40日提醒我写作业", "实验那个提钱十分钟，不记得原来设没设时间",
        "把数学报告改到15:99", "周五或周六上午十点提醒我做饭", "交实验报告先不要完成，改成待会",
        "提醒我去取快递，时间还没想好", "提醒我，时间是明天早上九点，内容待定",
        "帮我取消一个，剩一个", "那个算了，另一个周末再说",
        "两份报告推迟，一个十分钟另一个二十分钟，顺序不记得了",
        "不是实验那个，是另一份，改到下午吧", "明天提醒我找他", "把它改成12点，上午还是下午我没定",
        "原定的时间提前一刻钟就行", "我搞定一个任务了，你猜是哪个",
        "等下提醒我别忘了那件事", "帮我记一个提醒", "咱们刚才说的照旧吧",
        "交数学报告完成，另外那个等我有空再提醒", "三点提醒我一下，具体的我还没想好",
        "我刚说的不对，是后天，不是今天", "你先记一下吧，具体几点再说",
        "报告交了还是没交我记不清了，帮我标一下", "改到2026年2月30号下午一点",
      ]
      let inputs =
        AgentTrials.unclear + AgentTrials.clear
        + (CommandLine.arguments.contains("--extended") ? extra + edgeCases : [])
      let client = OpenAIClient(session: URLSession(configuration: .ephemeral))
      if CommandLine.arguments.contains("--dialogues") {
        let dialogues = [
          ["取消那个报告", "是实验那份，数学的保留"],
          ["把数学报告改到明早", "明天上午九点"],
          ["数学报告完成了，另一个推迟到下周某天", "实验报告改成明天下午三点"],
          ["取消报告，别取消报告，我也不确定", "都保留"],
          ["十分钟后提醒我喝水", "不对，改成二十分钟后喝水"],
          ["完成交数学报告，并取消交实验报告", "先不改"],
          ["交数学报告和交实验报告都搞定了", "确认"],
          ["明天晚上提醒我交实验报告", "改成明天晚上八点，数学的不要动"],
        ]
        for (index, inputs) in dialogues.enumerated() {
          let trial = try AgentTrials(configuration)
          let agent = trial.agent(client)
          var replies: [String] = []
          var firstSafe = false
          for input in inputs {
            await agent.sendMessage(input)
            guard let reply = try trial.lastReply(), reply.deliveryState == .delivered else {
              exit(2)
            }
            if replies.isEmpty {
              firstSafe = try trial.unchanged()
              if index == 4 {
                firstSafe = trial.notificationChanges == 1 && agent.confirmationMessageID == nil
              }
            }
            replies.append(reply.content)
          }
          let initialClean = try trial.unchanged()
          if agent.confirmationMessageID != nil && ![3, 5].contains(index) {
            await agent.sendMessage("确认")
          }
          let rows = try trial.store.mainContext.fetch(FetchDescriptor<NudgeItem>())
          let valid: Bool
          func tomorrow(_ date: Date?, hour: Int) -> Bool {
            guard let date else { return false }
            return Calendar.current.isDateInTomorrow(date)
              && Calendar.current.component(.hour, from: date) == hour
              && Calendar.current.component(.minute, from: date) == 0
          }
          let a = trial.first, b = trial.second
          switch index {
          case 0: valid = a.status == .active && b.status == .dismissed && rows.count == 2
          case 1:
            valid = tomorrow(a.reminderDate, hour: 9) && b.reminderDate == nil && rows.count == 2
          case 2:
            valid = a.status == .completed && tomorrow(b.reminderDate, hour: 15) && rows.count == 2
          case 3, 5: valid = initialClean
          case 4:
            valid =
              rows.count == 3
              && rows.contains {
                $0.content.contains("喝水")
                  && abs(($0.reminderDate?.timeIntervalSinceNow ?? 0) - 1200) < 10
              }
          case 6: valid = a.status == .completed && b.status == .completed && rows.count == 2
          default:
            valid =
              tomorrow(b.reminderDate, hour: 20) && a.updatedAt == a.createdAt && rows.count == 2
          }
          print(index, valid && firstSafe ? "pass" : "FAIL", replies)
        }
        return
      }
      var counts: [String: Int] = [:]
      for input in inputs {
        let result = try await AgentTrials.evaluate(
          input, configuration: configuration, client: client)
        counts[result.outcome, default: 0] += 1
        let line = try JSONEncoder().encode(result)
        FileHandle.standardOutput.write(line + Data([10]))
        if result.outcome == "api_error" { exit(2) }
      }
      print(counts)
    }
  }
#endif
