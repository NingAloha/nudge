import Foundation
import Observation
import SwiftData

#if os(macOS)
  import AppKit
#endif

enum SettingsPage: String, Identifiable {
  case home, model, notifications, conversation, trash, erase, cloud
  #if os(macOS)
    case shortcut
  #endif
  #if DEBUG
    case trials
  #endif

  var id: Self { self }
}

/// 应用级依赖容器：组装 SettingsStore、OpenAIClient、NotificationManager、SpeechInputService 与 Orchestrator
@MainActor
@Observable
final class AppEnvironment {
  let sync: CloudSync
  let modelContainer: ModelContainer
  let settingsStore: SettingsStore
  let openAIClient: OpenAIClient
  let notificationManager: NotificationManager
  let speechInputService: SpeechInputService
  let orchestrator: NudgeOrchestrator
  @ObservationIgnored private var expiryTask: Task<Void, Never>?

  /// 用于全局快捷键或快捷短句触发主输入框聚焦
  var composerFocusRequestID: UUID = UUID()
  var settingsSheet: SettingsPage?

  #if os(macOS)
    let globalHotKeyManager = GlobalHotKeyManager()
    var onOpenMainWindow: (@MainActor () -> Void)?
  #endif

  init(modelContainer: ModelContainer, sync: CloudSync) {
    self.sync = sync
    self.modelContainer = modelContainer
    let settings = SettingsStore()
    let client = OpenAIClient()
    let notifications = NotificationManager()
    let speech = SpeechInputService()
    let orchestrator = NudgeOrchestrator(
      modelContext: modelContainer.mainContext,
      settingsStore: settings,
      openAIClient: client,
      notificationManager: notifications
    )

    self.settingsStore = settings
    self.openAIClient = client
    self.notificationManager = notifications
    self.speechInputService = speech
    self.orchestrator = orchestrator

    orchestrator.syncEnabled = sync.active
    sync.observeImports { [weak self] in
      guard let self else { return }
      self.orchestrator.invalidateConversationState()
      self.refreshLocalState()
      Task { await self.reconcileNotifications() }
    }

    notifications.onActionReceived = { event in
      await orchestrator.handleNotificationAction(event)
    }
    notifications.configure()
    refreshLocalState()
    NotificationCenter.default.addObserver(
      forName: ModelContext.didSave,
      object: modelContainer.mainContext, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshLocalState()
      }
    }

    Task { @MainActor in
      await orchestrator.reconcileNotifications()
    }

    #if os(macOS)
      globalHotKeyManager.onHotKeyPressed = { [weak self] in
        self?.activateMainWindowAndFocusComposer()
      }
      syncGlobalHotKeySetting()
    #endif
  }

  private func refreshLocalState() {
    let context = modelContainer.mainContext
    AgendaPublisher.refresh(context)
    expiryTask?.cancel()
    var descriptor = FetchDescriptor<NudgeItem>(
      predicate: #Predicate { $0.trashExpiresAt != nil },
      sortBy: [SortDescriptor(\.trashExpiresAt)]
    )
    descriptor.fetchLimit = 1
    guard let next = try? context.fetch(descriptor).first?.trashExpiresAt else { return }
    expiryTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
        try Task.checkCancellation()
        guard let self else { return }
        try ScheduleClear.purgeExpired(in: self.modelContainer.mainContext)
      } catch is CancellationError {
        return
      } catch {
        // 暂时的读写错误会在下次启动、回前台或保存时重新检查。
        return
      }
    }
  }

  private(set) var dataResetID = UUID()

  func clearAllData(resetPreferences: Bool) throws -> Bool {
    try orchestrator.clearAllData()
    speechInputService.stopRecording()
    speechInputService.transcript = ""
    dataResetID = UUID()
    AgendaPublisher.clear()
    guard resetPreferences else { return true }
    guard settingsStore.resetPreferences() else { return false }
    #if os(macOS)
      syncGlobalHotKeySetting()
    #endif
    return true
  }

  func requestComposerFocus() {
    composerFocusRequestID = UUID()
  }

  func reconcileNotifications() async {
    await orchestrator.reconcileNotifications()
  }

  #if os(macOS)
    func syncGlobalHotKeySetting() {
      globalHotKeyManager.setEnabled(settingsStore.globalHotKeyEnabled)
    }

    func activateMainWindowAndFocusComposer() {
      NSApp.activate(ignoringOtherApps: true)
      if let mainWindow = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeKey }) {
        if mainWindow.isMiniaturized {
          mainWindow.deminiaturize(nil)
        }
        mainWindow.makeKeyAndOrderFront(nil)
      } else {
        onOpenMainWindow?()
      }
      requestComposerFocus()
    }
  #endif
}
