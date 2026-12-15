import CloudKit
import CoreData
import Foundation
import Observation
import SwiftData

/// 同一个本地库只在启动时选择一次镜像方式，避免两个容器同时写入同一文件。
@MainActor
@Observable
final class CloudSync {
  static let identifier = "iCloud.com.ningaloha.Nudge"
  private static let preference = "nudge.sync.privateCloud"
  #if NUDGE_CLOUDKIT
    static let supported = true
  #else
    static let supported = false
  #endif

  let active: Bool
  private(set) var requested: Bool
  private(set) var accountMessage: String?
  private var failedOperations: Set<Int> = []
  var eventMessage: String? {
    failedOperations.isEmpty ? nil : "同步暂时失败。本地记录仍保留，请检查网络、账户和 iCloud 空间。"
  }
  private let defaults: UserDefaults

  init(active: Bool, defaults: UserDefaults = .standard) {
    self.active = active
    self.defaults = defaults
    requested = defaults.bool(forKey: Self.preference)
  }

  var status: String {
    if !Self.supported { return "构建未配置" }
    if active != requested { return "重启生效" }
    if active && eventMessage != nil { return "同步异常" }
    return active ? "已开启" : "已关闭"
  }

  func request(_ enabled: Bool) {
    guard !enabled || Self.supported else { return }
    defaults.set(enabled, forKey: Self.preference)
    requested = enabled
  }

  static func open(defaults: UserDefaults = .standard) throws -> (ModelContainer, CloudSync) {
    let schema = Schema([ChatMessage.self, NudgeItem.self])
    let enabled = supported && defaults.bool(forKey: preference)
    let configuration = ModelConfiguration(
      schema: schema, isStoredInMemoryOnly: false, groupContainer: .none,
      cloudKitDatabase: enabled ? .private(identifier) : .none)
    let store = try ModelContainer(for: schema, configurations: [configuration])
    return (store, CloudSync(active: enabled, defaults: defaults))
  }

  static func recoverLocally() {
    UserDefaults.standard.set(false, forKey: preference)
  }

  static var cloudRequested: Bool {
    supported && UserDefaults.standard.bool(forKey: preference)
  }

  func checkAccount() async {
    guard Self.supported, requested || active else { return }
    do {
      switch try await CKContainer(identifier: Self.identifier).accountStatus() {
      case .available: accountMessage = "iCloud 账户可用"
      case .noAccount: accountMessage = "请在系统设置中登录 iCloud。"
      case .restricted: accountMessage = "此设备限制使用 iCloud。"
      default: accountMessage = "暂时无法确认 iCloud 账户，请稍后重试。"
      }
    } catch {
      accountMessage = "无法连接 iCloud，请检查网络和账户。"
    }
  }

  /// 仅在系统完成导入后刷新本机副作用。导出完成不代表其他设备已经收到数据。
  func observeImports(onImport: @escaping @MainActor () -> Void) {
    guard active else { return }
    NotificationCenter.default.addObserver(
      forName: NSPersistentCloudKitContainer.eventChangedNotification,
      object: nil, queue: .main
    ) { [weak self] notification in
      guard
        let event = notification.userInfo?[
          NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
          as? NSPersistentCloudKitContainer.Event, event.endDate != nil
      else { return }
      MainActor.assumeIsolated {
        guard let self else { return }
        if event.succeeded {
          self.failedOperations.remove(event.type.rawValue)
          if event.type == .import { onImport() }
        } else {
          self.failedOperations.insert(event.type.rawValue)
        }
      }
    }
  }
}
