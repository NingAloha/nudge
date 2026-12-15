import Foundation
import SwiftData
import SwiftUI
import UserNotifications

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// 原生 Settings 面板：服务预设、Keychain API Key、连通性测试、通知权限与 macOS 快捷键
struct SettingsView: View {
  @Environment(AppEnvironment.self) private var environment
  @Environment(\.dismiss) private var dismiss

  let isSheet: Bool
  @State private var path: [SettingsPage]

  init(isSheet: Bool = true, initialPage: SettingsPage = .home) {
    self.isSheet = isSheet
    _path = State(initialValue: initialPage == .home ? [] : [initialPage])
  }

  @Query(
    filter: #Predicate<NudgeItem> { $0.trashExpiresAt != nil }, sort: \NudgeItem.updatedAt,
    order: .reverse)
  private var trash: [NudgeItem]
  @State private var confirmSync = false
  @State private var confirmErase = false
  @State private var resetPreferences = false
  @State private var eraseResult: String?
  @State private var confirmClear = false
  @State private var clearFailed = false
  @State private var revealAPIKey: Bool = false
  @State private var isTestingConnection: Bool = false
  @State private var connectionResult: ConnectionTestResult?

  #if DEBUG
    @State private var trialReport = ""
    @State private var trialTask: Task<Void, Never>?
  #endif

  private var settings: SettingsStore {
    environment.settingsStore
  }

  private var notifications: NotificationManager {
    environment.notificationManager
  }

  var body: some View {
    NavigationStack(path: $path) {
      page(.home)
        .navigationDestination(for: SettingsPage.self) { page($0) }
    }
    #if os(macOS)
      .frame(minWidth: 440, minHeight: 480)
    #endif
    .task { await notifications.refreshAuthorizationStatus() }
  }

  private func page(_ destination: SettingsPage) -> some View {
    Form {
      switch destination {
      case .home: directory
      case .model: aiSection
      case .notifications: notificationSection
      case .cloud: cloudSection
      case .conversation: conversationSection
      case .trash: trashSection
      case .erase: eraseSection
      #if os(macOS)
        case .shortcut: macOSShortcutSection
      #endif
      #if DEBUG
        case .trials: trialSection
      #endif
      }
    }
    .formStyle(.grouped)
    #if os(macOS)
      // Settings 场景会居中排列自动生成的工具栏项。把返回操作与详情标题放在同一行。
      .navigationBarBackButtonHidden()
      .navigationTitle("设置")
      .safeAreaInset(edge: .top, spacing: 0) {
        if destination != .home {
          SettingsDetailHeader(title: destination.title) { path = [] }
        }
      }
    #else
      .navigationTitle(destination.title)
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
    #endif
    .toolbar {
      if isSheet {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
    }
    .onDisappear {
      if destination == .model { revealAPIKey = false }
      if destination == .erase { resetPreferences = false }
    }
  }

  @ViewBuilder private var directory: some View {
    Section("常用") {
      link(.notifications, "bell", notificationStatusText)
      #if os(macOS)
        link(.shortcut, "keyboard", settings.globalHotKeyEnabled ? "⌥ Space" : "已关闭")
      #endif
      link(.model, "sparkles", settings.isConfigured ? settings.model : "未配置")
    }
    Section("数据管理") {
      link(.cloud, "icloud", environment.sync.status)
      link(.trash, "trash", trash.isEmpty ? "空" : "\(trash.count) 项")
      link(
        .conversation, "bubble.left.and.bubble.right", environment.sync.active ? "iCloud" : "仅本机")
      link(.erase, "exclamationmark.triangle", "不可恢复")
    }
    #if DEBUG
      Section("开发者") {
        link(.trials, "testtube.2", trialTask == nil ? "" : "测试中")
      }
    #endif
  }

  private func link(_ destination: SettingsPage, _ symbol: String, _ status: String) -> some View {
    NavigationLink(value: destination) {
      LabeledContent {
        Text(status).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      } label: {
        Label(destination.title, systemImage: symbol).layoutPriority(1)
      }
      .contentShape(Rectangle())
    }
  }

  #if DEBUG
    private var trialSection: some View {
      Section("测试说明") {
        Text("用当前模型测试 16 条虚构指令，可能产生 API 费用。不会修改你的事项或发送通知。")
          .font(.caption)
        if trialTask == nil {
          Button("运行 API 测试") {
            let config = settings.makeClientConfiguration()
            trialReport = "准备测试…"
            trialTask = Task { @MainActor in
              defer { trialTask = nil }
              do {
                try await AgentTrials.run(config, client: environment.openAIClient) {
                  trialReport = $0
                }
              } catch {
                trialReport += Task.isCancelled ? "（已停止）" : "（测试环境初始化失败）"
              }
            }
          }.disabled(!settings.isConfigured)
        } else {
          Button("停止测试") { trialTask?.cancel() }
        }
        if !trialReport.isEmpty { Text(trialReport).textSelection(.enabled) }
      }.onDisappear { trialTask?.cancel() }
    }

  #endif

  private var syncWarning: String {
    if environment.sync.active { return "删除会同步到 iCloud 和其他已开启同步的设备。" }
    if environment.sync.requested { return "下次启动开启同步后，删除也可能同步到其他设备。" }
    return "当前仅在本机操作。"
  }

  private var cloudSection: some View {
    let sync = environment.sync
    return Section {
      Toggle(
        "使用 iCloud 同步",
        isOn: Binding(
          get: { sync.requested },
          set: { value in
            if value && !sync.active { confirmSync = true } else { sync.request(value) }
          })
      )
      .disabled(!CloudSync.supported)
      .confirmationDialog("开启 iCloud 同步？", isPresented: $confirmSync, titleVisibility: .visible) {
        Button("下次启动时开启") { sync.request(true) }
        Button("取消", role: .cancel) {}
      } message: {
        Text("本机已有的对话、日程和回收站将与当前 iCloud 账户合并。删除也会同步。请在个人设备上使用同一账户。")
      }
      if !CloudSync.supported {
        Label("此版本未配置 iCloud 签名。需要支持 CloudKit 的开发团队重新构建。", systemImage: "icloud.slash")
      } else {
        LabeledContent("当前模式", value: sync.active ? "iCloud 同步" : "仅本机")
        if sync.requested != sync.active {
          Text(sync.requested ? "完全退出并重新打开 Nudge 后开始同步。" : "重启前仍在同步。重启后保留本地副本，iCloud 中的数据不会删除。")
        }
        if sync.active || sync.requested {
          if let account = sync.accountMessage { Text(account) }
          if let error = sync.eventMessage { Text(error) }
          Button("检查 iCloud 账户") { Task { await sync.checkAccount() } }
        }
      }
    } footer: {
      Text("在每台设备上分别开启。同步对话、日程、完成记录和回收站。API Key、偏好和草稿留在本机。每台设备独立安排提醒，同步可能延迟。")
    }
    .task(id: sync.requested) { await sync.checkAccount() }
  }

  @ViewBuilder private var eraseSection: some View {
    Section("将永久删除") {
      Label("全部对话和输入草稿", systemImage: "bubble.left.and.bubble.right")
      Label("所有日程、完成记录和回收站内容", systemImage: "calendar")
      Label("待发送和已送达的通知、小组件数据", systemImage: "bell")
    }
    Section {
      Toggle("同时移除 API Key 并重置偏好设置", isOn: $resetPreferences)
    } footer: {
      Text(syncWarning + "密钥和偏好设置只影响本机。不会撤销服务商的密钥或删除服务商保存的记录。")
    }
    Section {
      Button("清空全部数据…", role: .destructive) { confirmErase = true }
        .confirmationDialog("永久清空全部数据？", isPresented: $confirmErase, titleVisibility: .visible) {
          Button("永久清空", role: .destructive) {
            do {
              let complete = try environment.clearAllData(resetPreferences: resetPreferences)
              connectionResult = nil
              resetPreferences = false
              eraseResult = complete ? "已清空所选数据。" : "日程、对话和提醒已清空。钥匙串删除失败，API Key 和偏好设置已保留。"
            } catch {
              eraseResult = "清空失败，原有数据已保留。"
            }
          }
          Button("取消", role: .cancel) {}
        } message: {
          Text(
            syncWarning
              + (resetPreferences
                ? "对话、日程、回收站及提醒将永久清空，同时移除本机 API Key 并重置偏好设置。无法撤销。"
                : "对话、日程、回收站及提醒将永久清空。API Key 和偏好设置会保留。无法撤销。"))
        }
    } footer: {
      Text("仅需删除消息？请返回「对话记录」，日程和提醒将保留。")
    }
    .alert(
      "清空结果",
      isPresented: Binding(get: { eraseResult != nil }, set: { if !$0 { eraseResult = nil } })
    ) {
      Button("好") { path = [] }
    } message: {
      Text(eraseResult ?? "")
    }
  }

  private var conversationSection: some View {
    Section {
      Button("清空对话", systemImage: "bubble.left.and.bubble.right", role: .destructive) {
        confirmClear = true
      }
      .confirmationDialog("清空全部对话？", isPresented: $confirmClear, titleVisibility: .visible) {
        Button("清空对话", role: .destructive) {
          do {
            try environment.orchestrator.clearConversation()
            if isSheet { dismiss() }
          } catch { clearFailed = true }
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text(syncWarning + "对话清空后无法恢复。日程、系统提醒和回收站不受影响。")
      }
      .alert("清空失败，原对话已保留", isPresented: $clearFailed) {
        Button("好", role: .cancel) {}
      }
    } header: {
      Text("消息记录")
    } footer: {
      Text(syncWarning + "保留日程和提醒。")
    }
  }

  private var trashSection: some View {
    Section {
      if trash.isEmpty {
        Text("回收站为空").foregroundStyle(.secondary)
      }
      ForEach(trash) { item in
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text(item.content).lineLimit(2)
            if let date = item.targetDate ?? item.reminderDate ?? item.completedAt {
              Text("原日期 \(date.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
            }
            if let expiry = item.trashExpiresAt {
              Text("将于 \(expiry.formatted(date: .abbreviated, time: .shortened)) 删除")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer()
          Button("恢复") { environment.orchestrator.toggleTrash(item) }
            .disabled(environment.orchestrator.isProcessing)
            .accessibilityLabel("恢复，\(item.content)")
        }
      }
    } header: {
      Text("最近移除")
    } footer: {
      Text("日程保留一个自然月。恢复时，只重新安排尚未到点的提醒。聊天记录单独保留。")
    }
  }

  // MARK: - Sections

  private var aiSection: some View {
    Section {
      Picker("服务预设", selection: presetBinding) {
        ForEach(AIProviderPreset.allCases) { preset in
          Text(preset.displayName).tag(preset)
        }
      }

      TextField("Base URL", text: baseURLBinding, prompt: Text("https://api.openai.com/v1"))
        #if os(iOS)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
        #endif
        .autocorrectionDisabled()

      VStack(alignment: .leading, spacing: 8) {
        TextField("Model", text: modelBinding, prompt: Text("gpt-4o-mini"))
          #if os(iOS)
            .textInputAutocapitalization(.never)
          #endif
          .autocorrectionDisabled()

        if !settings.selectedPreset.suggestedModels.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(settings.selectedPreset.suggestedModels, id: \.self) { modelName in
                Button {
                  settings.model = modelName
                } label: {
                  Text(modelName)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                      settings.model == modelName
                        ? Color.accentColor.opacity(0.15)
                        : Color.primary.opacity(0.06),
                      in: Capsule()
                    )
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
      }

      HStack {
        if revealAPIKey {
          TextField("API Key", text: apiKeyBinding, prompt: Text("sk-..."))
            #if os(iOS)
              .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
        } else {
          SecureField("API Key", text: apiKeyBinding, prompt: Text("sk-..."))
        }

        Button {
          revealAPIKey.toggle()
        } label: {
          Image(systemName: revealAPIKey ? "eye.slash" : "eye")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(revealAPIKey ? "隐藏 API Key" : "显示 API Key")
      }

      Toggle("优先使用 Structured Outputs", isOn: structuredOutputsBinding)
      Toggle(
        "图片仅在本机识别",
        isOn: Binding(
          get: { settings.localImages }, set: { settings.localImages = $0 }))
      if settings.localImages || !settings.isConfigured {
        Text("使用本机识别图片，不上传图片。").font(.caption).foregroundStyle(.secondary)
      } else {
        Text("图片会发送给 \(settings.makeClientConfiguration().imageModel) 识别，可能产生费用。请求失败时改用本机识别。")
          .font(.caption).foregroundStyle(.secondary)
      }

      HStack {
        Button {
          runConnectionTest()
        } label: {
          if isTestingConnection {
            HStack(spacing: 8) {
              ProgressView()
                .controlSize(.small)
              Text("正在测试连接…")
            }
          } else {
            Label("测试连接", systemImage: "antenna.radiowaves.left.and.right")
          }
        }
        .disabled(isTestingConnection || !settings.isConfigured)

        Spacer()

        if let connectionResult {
          Label(
            connectionResult.message,
            systemImage: connectionResult.succeeded
              ? "checkmark.circle.fill" : "exclamationmark.triangle"
          )
          .font(.caption)
          .foregroundStyle(connectionResult.succeeded ? Color.accentColor : .secondary)
          .lineLimit(2)
          .multilineTextAlignment(.trailing)
        }
      }
    } header: {
      Text("服务配置")
    } footer: {
      Text("API Key 仅安全保存在本机系统 Keychain 中。若兼容端点不支持 json_schema，Nudge 会自动降级为 json_object 模式。")
    }
  }

  private var notificationSection: some View {
    Section {
      HStack {
        Text("通知权限")
        Spacer()
        Text(notificationStatusText)
          .foregroundStyle(.secondary)
      }

      switch notifications.authorizationStatus {
      case .notDetermined:
        Button("开启交互式通知提醒") {
          Task {
            let granted = await notifications.requestAuthorization()
            if granted {
              await environment.reconcileNotifications()
            }
          }
        }
      case .denied:
        Button("前往系统设置开启通知") {
          openSystemNotificationSettings()
        }
      case .authorized, .provisional, .ephemeral:
        Label("已就绪，支持在通知上直接回复或一键延后", systemImage: "checkmark.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
      @unknown default:
        EmptyView()
      }
    } header: {
      Text("交互式通知提醒")
    }
  }

  #if os(macOS)
    private var macOSShortcutSection: some View {
      Section {
        Toggle("全局快捷键呼出 (⌥ Space)", isOn: globalHotKeyBinding)
      } header: {
        Text("快捷入口")
      } footer: {
        Text("在任意应用中按下 Option + Space，即可唤起 Nudge 并聚焦输入框。")
      }
    }
  #endif

  // MARK: - Bindings

  private var presetBinding: Binding<AIProviderPreset> {
    Binding(
      get: { settings.selectedPreset },
      set: { newPreset in
        settings.applyPreset(newPreset)
        connectionResult = nil
      }
    )
  }

  private var baseURLBinding: Binding<String> {
    Binding(
      get: { settings.baseURL },
      set: { settings.baseURL = $0 }
    )
  }

  private var modelBinding: Binding<String> {
    Binding(
      get: { settings.model },
      set: { settings.model = $0 }
    )
  }

  private var apiKeyBinding: Binding<String> {
    Binding(
      get: { settings.apiKey },
      set: { settings.apiKey = $0 }
    )
  }

  private var structuredOutputsBinding: Binding<Bool> {
    Binding(
      get: { settings.preferStructuredOutputs },
      set: { settings.preferStructuredOutputs = $0 }
    )
  }

  #if os(macOS)
    private var globalHotKeyBinding: Binding<Bool> {
      Binding(
        get: { settings.globalHotKeyEnabled },
        set: { newValue in
          settings.globalHotKeyEnabled = newValue
          environment.syncGlobalHotKeySetting()
        }
      )
    }
  #endif

  // MARK: - Actions

  private func runConnectionTest() {
    isTestingConnection = true
    connectionResult = nil
    let config = settings.makeClientConfiguration(timeoutInterval: 15)

    Task {
      let clock = ContinuousClock()
      let start = clock.now
      do {
        _ = try await environment.openAIClient.testConnection(configuration: config)
        let elapsed = start.duration(to: clock.now)
        let ms = Int(
          (Double(elapsed.components.seconds) * 1000)
            + (Double(elapsed.components.attoseconds) / 1e15))
        connectionResult = ConnectionTestResult(
          succeeded: true,
          message: "连接正常 · \(max(1, ms)) ms"
        )
      } catch {
        connectionResult = ConnectionTestResult(
          succeeded: false,
          message: error.localizedDescription
        )
      }
      isTestingConnection = false
    }
  }

  private var notificationStatusText: String {
    switch notifications.authorizationStatus {
    case .notDetermined: "未授权"
    case .denied: "已关闭"
    case .authorized: "已开启"
    case .provisional: "临时授权"
    case .ephemeral: "仅本次"
    @unknown default: "未知"
    }
  }

  private func openSystemNotificationSettings() {
    #if os(macOS)
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
      {
        NSWorkspace.shared.open(url)
      }
    #elseif os(iOS)
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
    #endif
  }
}

#if os(macOS)
  private struct SettingsDetailHeader: View {
    let title: String
    let back: () -> Void

    var body: some View {
      HStack(spacing: 8) {
        Button(action: back) {
          Image(systemName: "chevron.backward")
            .font(.body.weight(.semibold))
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityLabel("返回设置")
        .help("返回设置 (⌘[)")

        Text(title)
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16)
      .padding(.top, 8)
    }
  }
#endif

private struct ConnectionTestResult {
  let succeeded: Bool
  let message: String
}

private extension SettingsPage {
  var title: String {
    switch self {
    case .home: "设置"
    case .model: "AI 模型与接口"
    case .notifications: "通知与提醒"
    case .cloud: "iCloud 同步"
    case .conversation: "对话记录"
    case .trash: "回收站"
    case .erase: "清空全部数据"
    #if os(macOS)
      case .shortcut: "全局快捷键"
    #endif
    #if DEBUG
      case .trials: "Agent 回归测试"
    #endif
    }
  }
}
