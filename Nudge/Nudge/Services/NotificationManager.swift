import Foundation
import Observation
import UserNotifications

#if os(iOS)
  import UIKit
#endif

nonisolated enum NotificationActionKind: Sendable {
  case markDone
  case snooze30m
  case textReply(String)
}

nonisolated struct NotificationActionEvent: Sendable {
  let itemID: UUID
  let nudgePrompt: String?
  let requestIdentifier: String
  let action: NotificationActionKind
}

private nonisolated final class NotificationCompletionBox: @unchecked Sendable {
  private let handler: () -> Void

  init(_ handler: @escaping () -> Void) {
    self.handler = handler
  }

  func finish() {
    handler()
  }
}

private nonisolated struct PendingNotificationSummary: Sendable {
  let identifier: String
  let itemID: UUID?
}

/// 负责注册交互式通知（UNTextInputNotificationAction）、调度自然语言提醒、以及后台回复闭环
@MainActor
@Observable
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
  nonisolated enum Identifiers {
    static let categoryCheckIn = "NUDGE_CHECKIN"
    static let actionTextReply = "NUDGE_TEXT_REPLY"
    static let actionMarkDone = "NUDGE_MARK_DONE"
    static let actionSnooze30m = "NUDGE_SNOOZE_30M"
    static let userInfoItemID = "itemID"
    static let userInfoPrompt = "nudgePrompt"
    static let userInfoContent = "content"
  }

  private let center: UNUserNotificationCenter

  private var reminderGeneration = UUID()
  private(set) var failedRequests = Set<String>()
  var authorizationStatus: UNAuthorizationStatus = .notDetermined
  var onActionReceived: (@MainActor (NotificationActionEvent) async -> Void)?

  init(center: UNUserNotificationCenter = .current()) {
    self.center = center
    super.init()
  }

  func configure() {
    center.delegate = self
    registerCategories()
    Task {
      await refreshAuthorizationStatus()
    }
  }

  func registerCategories() {
    let replyAction = UNTextInputNotificationAction(
      identifier: Identifiers.actionTextReply,
      title: "回复",
      options: [],
      textInputButtonTitle: "发送",
      textInputPlaceholder: "比如：发了 / 推迟一小时"
    )

    let doneAction = UNNotificationAction(
      identifier: Identifiers.actionMarkDone,
      title: "搞定了",
      options: []
    )

    let snoozeAction = UNNotificationAction(
      identifier: Identifiers.actionSnooze30m,
      title: "半小时后再叫我",
      options: []
    )

    let category = UNNotificationCategory(
      identifier: Identifiers.categoryCheckIn,
      actions: [replyAction, doneAction, snoozeAction],
      intentIdentifiers: [],
      options: [.customDismissAction]
    )

    center.setNotificationCategories([category])
  }

  func requestAuthorization() async -> Bool {
    do {
      let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
      await refreshAuthorizationStatus()
      return granted
    } catch {
      await refreshAuthorizationStatus()
      return false
    }
  }

  func refreshAuthorizationStatus() async {
    let settings = await center.notificationSettings()
    authorizationStatus = settings.authorizationStatus
  }

  static func makeNotificationIdentifier(for item: NudgeItem) -> String {
    // 两台离线设备可能有相同的延后次数，但把提醒改到了不同时间。
    let second = item.reminderDate?.timeIntervalSince1970.rounded(.down) ?? 0
    return "nudge.item.\(item.id.uuidString).\(item.deferCount).\(second)"
  }

  /// 为条目调度本地通知；若已过触发时间或非活跃状态则自动清理旧通知
  func scheduleReminder(for item: NudgeItem) {
    if let previousIdentifier = item.notificationIdentifier {
      cancelReminder(identifier: previousIdentifier)
    }

    let identifier = Self.makeNotificationIdentifier(for: item)
    if item.notificationIdentifier != identifier { item.notificationIdentifier = identifier }
    center.removePendingNotificationRequests(withIdentifiers: [identifier])

    guard item.status == .active,
      let reminderDate = item.reminderDate
    else {
      return
    }

    let interval = reminderDate.timeIntervalSinceNow
    guard interval > 0 else {
      return
    }

    let content = UNMutableNotificationContent()
    content.title = "Nudge"
    let fallbackPrompt = "顺便问一句，「\(item.content)」弄得怎么样啦？"
    let prompt = item.nudgePrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
    content.body = (prompt?.isEmpty == false ? prompt! : fallbackPrompt)
    content.sound = .default
    content.categoryIdentifier = Identifiers.categoryCheckIn
    content.threadIdentifier = Self.dayThreadIdentifier(for: reminderDate)
    content.userInfo = [
      Identifiers.userInfoItemID: item.id.uuidString,
      Identifiers.userInfoPrompt: content.body,
      Identifiers.userInfoContent: item.content,
    ]

    let trigger: UNNotificationTrigger
    if interval <= 3600 {
      // 一小时内按秒计算相对间隔，实际投递时间由系统决定。
      trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
    } else {
      let components = Calendar.current.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: reminderDate
      )
      trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    let generation = reminderGeneration
    center.add(request) { [weak self] error in
      let failed = error != nil
      Task { @MainActor [weak self] in
        guard let self else { return }
        guard generation == self.reminderGeneration else {
          self.cancelReminder(identifier: identifier)
          return
        }
        if failed {
          self.failedRequests.insert(identifier)
        } else {
          self.failedRequests.remove(identifier)
        }
      }
    }
  }

  func cancelReminder(for item: NudgeItem) {
    let identifier = item.notificationIdentifier ?? "nudge.item.\(item.id.uuidString)"
    cancelReminder(identifier: identifier)
  }

  func cancelReminder(identifier: String) {
    failedRequests.remove(identifier)
    center.removePendingNotificationRequests(withIdentifiers: [identifier])
    center.removeDeliveredNotifications(withIdentifiers: [identifier])
  }

  func removeAllReminders() {
    reminderGeneration = UUID()
    failedRequests.removeAll()
    center.removeAllDeliveredNotifications()
    center.removeAllPendingNotificationRequests()
  }

  /// 防孤儿通知清理：仅保留属于 `validItemIDs`（且若提供了预期 identifier 则与之匹配）的待触发通知
  func pruneOrphanPendingNotifications(
    validItemIDs: Set<UUID>,
    validNotificationIdentifiersByItemID: [UUID: String] = [:]
  ) async {
    guard !validItemIDs.isEmpty else {
      center.removeAllPendingNotificationRequests()
      return
    }

    let pendingSummaries = await fetchPendingNotificationSummaries()
    let orphanIdentifiers: [String] = pendingSummaries.compactMap { summary in
      guard let itemID = summary.itemID, validItemIDs.contains(itemID) else {
        return summary.identifier
      }
      if let expectedIdentifier = validNotificationIdentifiersByItemID[itemID],
        summary.identifier != expectedIdentifier
      {
        return summary.identifier
      }
      return nil
    }

    if !orphanIdentifiers.isEmpty {
      center.removePendingNotificationRequests(withIdentifiers: orphanIdentifiers)
    }
  }

  /// 启动/清空后对账：清理所有不在有效活跃提醒集合中的孤儿通知，并为缺失的未来活跃提醒补齐调度
  @discardableResult
  func syncPendingNotifications(fetchActiveReminderItems: @MainActor () -> [NudgeItem]) async
    -> Bool
  {
    let initialActiveItems = fetchActiveReminderItems()
    guard !initialActiveItems.isEmpty else {
      center.removeAllPendingNotificationRequests()
      return false
    }

    let pendingSummaries = await fetchPendingNotificationSummaries()

    // await 返回后重新在 MainActor 读取最新有效条目，避免并发增删导致的竞态误删
    let currentActiveItems = fetchActiveReminderItems()
    let validItemIDs = Set(currentActiveItems.map(\.id))
    guard !validItemIDs.isEmpty else {
      center.removeAllPendingNotificationRequests()
      return false
    }

    let expectedIdentifiersByItemID = Dictionary(
      currentActiveItems.map { item in
        (item.id, Self.makeNotificationIdentifier(for: item))
      },
      uniquingKeysWith: { first, _ in first }
    )

    var keptIdentifiers = Set<String>()
    var orphanIdentifiers: [String] = []
    for summary in pendingSummaries {
      guard let itemID = summary.itemID, validItemIDs.contains(itemID) else {
        orphanIdentifiers.append(summary.identifier)
        continue
      }
      if let expectedIdentifier = expectedIdentifiersByItemID[itemID],
        summary.identifier != expectedIdentifier
      {
        orphanIdentifiers.append(summary.identifier)
        continue
      }
      keptIdentifiers.insert(summary.identifier)
    }

    if !orphanIdentifiers.isEmpty {
      center.removePendingNotificationRequests(withIdentifiers: orphanIdentifiers)
    }

    var didMutateItemMetadata = false
    for item in currentActiveItems {
      guard let reminderDate = item.reminderDate,
        reminderDate.timeIntervalSinceNow > 0,
        let expectedIdentifier = expectedIdentifiersByItemID[item.id]
      else {
        continue
      }

      if !keptIdentifiers.contains(expectedIdentifier)
        || item.notificationIdentifier != expectedIdentifier
      {
        scheduleReminder(for: item)
        didMutateItemMetadata = true
      }
    }

    return didMutateItemMetadata
  }

  @discardableResult
  func syncPendingNotifications(with items: [NudgeItem]) async -> Bool {
    let activeReminderItems = items.filter { $0.status == .active && $0.reminderDate != nil }
    return await syncPendingNotifications { activeReminderItems }
  }

  private func fetchPendingNotificationSummaries() async -> [PendingNotificationSummary] {
    await withCheckedContinuation { continuation in
      center.getPendingNotificationRequests { requests in
        let summaries = requests.map { request in
          PendingNotificationSummary(
            identifier: request.identifier,
            itemID: Self.extractItemID(from: request)
          )
        }
        continuation.resume(returning: summaries)
      }
    }
  }

  nonisolated private static func extractItemID(from request: UNNotificationRequest) -> UUID? {
    if let rawID = request.content.userInfo[Identifiers.userInfoItemID] as? String,
      let uuid = UUID(uuidString: rawID)
    {
      return uuid
    }

    let prefix = "nudge.item."
    guard request.identifier.hasPrefix(prefix) else { return nil }
    let remainder = request.identifier.dropFirst(prefix.count)
    let uuidPart = remainder.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
      .first
    return uuidPart.flatMap { UUID(uuidString: String($0)) }
  }

  private static func dayThreadIdentifier(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return "nudge.day.\(formatter.string(from: date))"
  }

  // MARK: - UNUserNotificationCenterDelegate

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .sound, .list])
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let completionBox = NotificationCompletionBox(completionHandler)
    let userInfo = response.notification.request.content.userInfo

    guard let itemIDString = userInfo[Identifiers.userInfoItemID] as? String,
      let itemID = UUID(uuidString: itemIDString)
    else {
      completionBox.finish()
      return
    }

    let prompt = userInfo[Identifiers.userInfoPrompt] as? String

    let actionKind: NotificationActionKind?
    switch response.actionIdentifier {
    case Identifiers.actionMarkDone:
      actionKind = .markDone
    case Identifiers.actionSnooze30m:
      actionKind = .snooze30m
    case Identifiers.actionTextReply:
      if let textResponse = response as? UNTextInputNotificationResponse {
        let trimmed = textResponse.userText.trimmingCharacters(in: .whitespacesAndNewlines)
        actionKind = trimmed.isEmpty ? nil : .textReply(trimmed)
      } else {
        actionKind = nil
      }
    default:
      actionKind = nil
    }

    guard let actionKind else {
      completionBox.finish()
      return
    }

    let event = NotificationActionEvent(
      itemID: itemID,
      nudgePrompt: prompt,
      requestIdentifier: response.notification.request.identifier,
      action: actionKind
    )

    Task { @MainActor in
      #if os(iOS)
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(
          withName: "NudgeNotificationReply"
        ) {
          if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
          }
        }
        defer {
          if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
          }
        }
      #endif

      await self.onActionReceived?(event)
      completionBox.finish()
    }
  }
}

extension NotificationManager: ReminderScheduling {}
