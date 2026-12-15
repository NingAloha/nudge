// 从仓库根目录执行 bash Nudge/Tests/run.sh
import CoreData
import Foundation
import SwiftData

@main
struct ReminderChecks {
  @MainActor static func main() async throws {
    typealias Resolver = OfflineReplyResolver
    for text in [
      "晚点", "等会", "ok", "算了", "还没完成", "没搞定", "不要取消", "完成了吗？", "book", "not done", "以后", "推迟到明天",
      "一小时三十分钟", "0分钟",
    ] {
      precondition(Resolver.resolve(text) == .unrecognized, text)
    }
    for text in ["发了", "我已经完成了！", "搞定啦", "DONE"] {
      precondition(Resolver.resolve(text) == .markDone, text)
    }
    for text in ["不做了", "取消提醒"] {
      precondition(Resolver.resolve(text) == .dismiss, text)
    }
    let durations: [String: TimeInterval] = [
      "再过十五分钟叫我": 900, "推迟四十五分钟": 2700, "半小时后再叫我": 1800,
      "一个半小时": 5400, "两小时": 7200, "延后十分钟": 600,
      "还没完成，30分钟后提醒我": 1800, "再过 30 秒": 30, "snooze 5 min": 300,
      "九十九分钟": 5940,
    ]
    for (text, expected) in durations {
      guard case let .snooze(seconds, _) = Resolver.resolve(text),
        seconds == expected
      else { fatalError(text) }
    }
    precondition(Resolver.extractDuration(from: "报告第2版再过十五分钟提醒我")?.seconds == 900)
    precondition(Resolver.extractDuration(from: "1.5小时") == nil)

    let container = try ModelContainer(
      for: NudgeItem.self, ChatMessage.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let now = Date.now
    let future = now.addingTimeInterval(120)
    let item = NudgeItem(kind: .scheduledAction, content: "测试", reminderDate: future)
    container.mainContext.insert(item)
    item.markCompleted(at: now)
    try container.mainContext.save()
    let context = ModelContext(container)
    let saved = try context.fetch(FetchDescriptor<NudgeItem>())[0]
    precondition(!saved.isActiveAction)
    saved.undoCompletion(at: now.addingTimeInterval(10))
    precondition(saved.isActiveAction && saved.reminderDate == future && saved.completedAt == nil)
    saved.markCompleted(at: now.addingTimeInterval(20))
    saved.undoCompletion(at: future)
    precondition(saved.isActiveAction && saved.reminderDate == nil)
    // 检查 SwiftData 生成的实际模型，防止新增字段破坏 CloudKit 镜像。
    guard
      let model = NSManagedObjectModel.makeManagedObjectModel(for: ChatMessage.self, NudgeItem.self)
    else { fatalError("Cannot inspect SwiftData schema") }
    precondition(model.entities.count == 2)
    for entity in model.entities {
      precondition(entity.uniquenessConstraints.isEmpty)
      for attribute in entity.attributesByName.values {
        precondition(attribute.isOptional || attribute.defaultValue != nil, attribute.name)
      }
      for relationship in entity.relationshipsByName.values {
        precondition(
          relationship.isOptional && relationship.inverseRelationship != nil, relationship.name)
        precondition(relationship.deleteRule != .denyDeleteRule)
      }
    }
    print("CloudKit schema compatibility checks passed")
    let firstID = NotificationManager.makeNotificationIdentifier(for: item)
    item.reminderDate = future.addingTimeInterval(600)
    precondition(firstID != NotificationManager.makeNotificationIdentifier(for: item))
    let suite = "NudgeTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let sync = CloudSync(active: false, defaults: defaults)
    precondition(!sync.active && !sync.requested)
    sync.request(true)
    precondition(!sync.active && sync.requested == CloudSync.supported)
    let restarted = CloudSync(active: sync.requested, defaults: defaults)
    precondition(restarted.requested == CloudSync.supported)
    restarted.request(false)
    precondition(!restarted.requested && restarted.active == CloudSync.supported)
    print("Cloud preference and cross-device reminder revision checks passed")
    print("Reminder checks passed")
    try await AgentChecks.run()
  }
}
