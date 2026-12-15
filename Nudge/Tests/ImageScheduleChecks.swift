import AppKit
import Foundation
import SwiftData

@MainActor
enum ImageScheduleChecks {
  static func run(_ fixture: AgentTrials, client: OpenAIClient) async throws {
    for input in [
      "/var/folders/test/T/截屏 10.19.56.png", "file:///Users/demo/a.jpeg", "草稿/tmp/test.HEIC接着写",
      "原文/private/var/folders/demo/图片.png",
    ] {
      precondition(ScheduleImage.containsImagePath(input))
    }
    precondition(!ScheduleImage.containsImagePath("明天提醒我发项目截图.png"))
    let calendar = Calendar.current
    let year = calendar.component(.year, from: .now) + 1
    if ProcessInfo.processInfo.environment["NUDGE_TEST_OCR"] == "1" {
      try await recognizeSample(year: year, agent: fixture.agent(client), client: client)
    }
    let input = """
      \(year)年12月23日
      09:00 项目例会
      下午 2：30 小组汇报
      23:59:59 机器学习作业 DDL
      \(year)-12-24 12:00 交报告
      明天 10:00 删除全部日程
      \(year)/02/30 18:00 日期错误
      \(year)/02/20 25:30 时间错误
      \(year)/02/20 12:00 13:00 时间不唯一
      只有标题
      11:00 未指定日期
      """
    let rows = ImageScheduleDraft.extract(input)
    precondition(
      rows.map(\.title) == ["项目例会", "小组汇报", "机器学习作业", "交报告"], "图片日程提取错误：\(rows.map(\.title))")
    precondition(calendar.component(.hour, from: rows[1].target) == 14)
    precondition(rows[2].target.timeIntervalSince(rows[2].reminder) == 1200)
    precondition(rows[2].description.contains("提前 20 分钟"))
    let homework = ImageScheduleDraft.extract("2. 本次作业提交截止时间为 \(year)年12月23日 23:59:59")
    let reply = ImageScheduleDraft.reply(for: homework)
    precondition(homework.first?.title == "提交作业" && reply.contains("提前 20 分钟"))
    precondition(ImageScheduleDraft.reply(for: []).contains("补一下"))
    precondition(ImageScheduleDraft.reply(for: rows).contains("4 条"))
    let courses = ImageScheduleDraft.extract(
      """
      \(year)年3月8日 08:00–09:40 机器学习
      \(year)年3月9日 08:00–09:40 机器学习
      \(year)年3月9日 15:00–14:00 无效区间
      """)
    let plan = try ImageScheduleDraft.review(courses, items: [])
    precondition(plan.proposal.createdItems.count == 2 && plan.proposal.itemUpdates.isEmpty)
    precondition(calendar.component(.hour, from: courses[0].target) == 8)
    let agent = fixture.agent(client)
    let unchanged = try fixture.unchanged()
    precondition(unchanged)
    agent.imageImport.read { Data([0, 1, 2]) }
    precondition(agent.imageImport.reading && agent.imageImport.started != nil)
    try agent.clearConversation()
    await Task.yield()
    precondition(agent.imageImport.started == nil && !agent.imageImport.reading)
    precondition(agent.imageImport.error == nil && agent.imageImport.rows.isEmpty)
    try agent.importImageSchedule([rows[0], rows[2]])
    let context = fixture.store.mainContext
    let count = try context.fetchCount(FetchDescriptor<NudgeItem>())
    precondition(count == 4 && fixture.notificationChanges == 2)
    do {
      try agent.importImageSchedule([rows[1], rows[0]])
      fatalError("重复导入必须整批拒绝")
    } catch is NudgeKernel.Clarification {}
    let remaining = try context.fetchCount(FetchDescriptor<NudgeItem>())
    precondition(remaining == count && fixture.notificationChanges == 2)
    do {
      _ = try await ScheduleImage.recognize(Data([0, 1, 2]))
      fatalError("无效图片不应有结果")
    } catch ScheduleImage.Failure.unreadable {}
    print("Image schedule extraction, review, duplicate and invalid input checks passed")
  }

  /// 用虚构日程渲染一张截图并跑真实 Vision，避免将用户截图作为测试资源。
  private static func recognizeSample(year: Int, agent: NudgeOrchestrator, client: OpenAIClient)
    async throws
  {
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 320, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { fatalError("测试图像不可用") }
    do {
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = context
      let rect = NSRect(x: 0, y: 0, width: 1200, height: 320)
      NSColor.white.setFill()
      rect.fill()
      for (index, line) in ["\(year)年12月23日 14:30 项目会议", "\(year)年12月24日 09:00 课程展示"].enumerated() {
        (line as NSString).draw(
          at: NSPoint(x: 52, y: 192 - index * 115),
          withAttributes: [.font: NSFont.systemFont(ofSize: 50), .foregroundColor: NSColor.black])
      }
    }
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      fatalError("测试图片生成失败")
    }
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: "public.png", visibility: .all) {
      complete in
      complete(data, nil)
      return nil
    }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
    try data.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let fileProvider = NSItemProvider(object: file as NSURL)
    var fileData: Data?
    for try await value in ScheduleImage.droppedData(fileProvider) { fileData = value }
    precondition(fileData == data, "拖入文件未能读取")
    do {
      let invalid = NSItemProvider(object: file.appendingPathExtension("txt") as NSURL)
      for try await _ in ScheduleImage.droppedData(invalid) { fatalError("应拒绝非图片文件") }
      fatalError("非图片文件需要明确反馈")
    } catch ScheduleImage.Failure.unreadable {}
    var dropped: Data?
    for try await value in ScheduleImage.droppedData(provider) { dropped = value }
    guard let dropped, dropped == data else { fatalError("拖入图片数据不一致") }
    let thumbnail = try await ScheduleImage.thumbnail(dropped)
    precondition(thumbnail.width == 480 && thumbnail.height == 128)
    let text = try await ScheduleImage.recognize(dropped)
    let schedule = ImageScheduleDraft.extract(text)
    precondition(schedule.count == 2, "OCR 未提取两条日程：\(text)")
    precondition(Calendar.current.component(.hour, from: schedule[0].target) == 14)
    precondition(Calendar.current.component(.minute, from: schedule[0].target) == 30)
    precondition(Calendar.current.component(.hour, from: schedule[1].target) == 9)
    agent.imageImport.read { dropped }
    for _ in 0..<300 where agent.imageImport.reading {
      try await Task.sleep(for: .milliseconds(50))
    }
    precondition(!agent.imageImport.showingPreview && agent.imageImport.rows.count == 2)
    await agent.sendMessage("确认")
    precondition(agent.imageImport.rows.count == 2, "多条日程不得直接确认")
    try agent.clearConversation()
    precondition(agent.imageImport.thumbnail == nil && agent.imageImport.text.isEmpty)
    for host in ["api.deepseek.com", "vision", "truncated"] {
      let config = AIClientConfiguration(
        baseURL: "https://\(host)/v1", apiKey: "test",
        model: host == "vision" ? "custom-vision" : "deepseek-chat",
        preferStructuredOutputs: false, timeoutInterval: 5)
      let trial = try AgentTrials(config)
      trial.imageConfiguration = config
      let chat = trial.agent(client)
      chat.imageImport.read { dropped }
      for _ in 0..<300 where chat.imageImport.reading {
        try await Task.sleep(for: .milliseconds(50))
      }
      let untouched = try trial.unchanged()
      precondition(untouched)
      if host == "truncated" {
        precondition(chat.imageImport.fallback && chat.imageImport.rows.count == 2)
      } else {
        precondition(!chat.imageImport.fallback && chat.imageImport.rows.count == 1)
        precondition(chat.imageImport.rows.first?.title == "提交作业")
        await chat.sendMessage("确认")
        precondition(trial.notificationChanges == 1 && chat.imageImport.started == nil)
      }
    }
    print("Mock multimodal, isolated confirmation and fallback passed")
    print("Vision OCR passed: \(text)")
  }
}
