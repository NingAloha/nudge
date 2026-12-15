import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Nudge 主界面：顶部「今日双向时间镜」+ 1 对 1 原生对话流 + 底部单输入框
struct RootChatView: View {
  @Environment(\.scenePhase) private var scenePhase
  @Environment(AppEnvironment.self) private var environment
  #if os(macOS)
    @Environment(\.openWindow) private var openWindow
  #endif

  @Query(sort: \ChatMessage.createdAt) private var messages: [ChatMessage]
  @Query(sort: \NudgeItem.createdAt) private var items: [NudgeItem]

  private var imageImport: ImageScheduleImport { orchestrator.imageImport }
  @State private var targetingImage = false
  @State private var composerText: String = ""
  @State private var isMirrorExpanded: Bool = false

  private var orchestrator: NudgeOrchestrator {
    environment.orchestrator
  }

  private var canImportImage: Bool {
    !orchestrator.isProcessing && !environment.speechInputService.isRecording
      && !imageImport.reading && !imageImport.showingPreview
  }

  private var settings: SettingsStore {
    environment.settingsStore
  }

  private var itemsByID: [UUID: NudgeItem] {
    Dictionary(
      items
        .filter { !$0.isDeleted && $0.modelContext != nil }
        .map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        VStack(spacing: 8) {
          TodayMirrorHeaderView(
            items: items,
            isExpanded: $isMirrorExpanded,
            onClear: { orchestrator.toggleTrash($0) },
            onCorrect: { orchestrator.correctFootprint($0, source: .chat) }
          ) { item in
            orchestrator.toggleCompletion(for: item)
          }

          if !settings.isConfigured {
            missingConfigBanner
          } else if let warning = notificationWarning {
            Button {
              environment.settingsSheet = .notifications
            } label: {
              Label(warning, systemImage: "bell.slash")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
            }.buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)

        ChatTimelineView(
          messages: messages,
          itemsByID: itemsByID,
          isProcessing: orchestrator.isProcessing,
          imageImport: imageImport,
          onSelectSuggestion: { suggestion in
            composerText = suggestion
            environment.requestComposerFocus()
          },
          onRetryMessage: { failedMessage in
            Task {
              await orchestrator.retryFailedMessage(failedMessage)
            }
          }
        )

        ChatComposerView(
          text: $composerText,
          isProcessing: orchestrator.isProcessing
        ) {
          sendCurrentText()
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 12)
      }
      .environment(imageImport)
      .contentShape(Rectangle())
      .onDrop(of: [.image, .fileURL], isTargeted: $targetingImage) { providers in
        guard canImportImage else { return false }
        return imageImport.receive(providers)
      }
      .overlay {
        if targetingImage && canImportImage {
          RoundedRectangle(cornerRadius: 18)
            .fill(Color.accentColor.opacity(0.07))
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
            .padding(8)
            .overlay {
              Label("松开以识别图片中的日程", systemImage: "photo")
                .padding().background(.regularMaterial, in: Capsule())
            }
            .allowsHitTesting(false)
        }
      }
      .navigationTitle("Nudge")
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button {
            environment.settingsSheet = .home
          } label: {
            Image(systemName: "gearshape")
          }
          .accessibilityLabel("设置")
          .help("设置")
        }
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        Task {
          await environment.notificationManager.refreshAuthorizationStatus()
          await environment.reconcileNotifications()
        }
      }
    }
    .sheet(item: settingsSheetBinding) { page in
      SettingsView(initialPage: page)
    }
    .onChange(of: orchestrator.shouldHighlightMirror) { _, shouldHighlight in
      guard shouldHighlight else { return }
      withAnimation(.snappy(duration: 0.25)) {
        isMirrorExpanded = true
      }
      orchestrator.shouldHighlightMirror = false
    }
    .onChange(of: environment.dataResetID) { _, _ in
      composerText = ""
      isMirrorExpanded = false
    }
    .onAppear {
      #if os(macOS)
        environment.onOpenMainWindow = { [openWindow] in
          openWindow(id: "main")
        }
      #endif
    }
  }

  private var notificationWarning: String? {
    let manager = environment.notificationManager
    let upcoming = items.filter { $0.status == .active && ($0.reminderDate ?? .distantPast) > .now }
    guard !upcoming.isEmpty else { return nil }
    if manager.authorizationStatus == .denied {
      return "事项已保存，系统通知已关闭。点此查看设置。"
    }
    if upcoming.contains(where: { manager.failedRequests.contains($0.notificationIdentifier ?? "") }
    ) {
      return "有提醒未能加入系统通知，点此检查设置。"
    }
    return nil
  }

  private var missingConfigBanner: some View {
    Button {
      environment.settingsSheet = .model
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "key")
          .font(.caption)
          .foregroundStyle(Color.accentColor)
        Text("尚未配置 AI 接口与 API Key，点此完成设置即可开始使用")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer()
        Image(systemName: "chevron.right")
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
      }
    }
    .buttonStyle(.plain)
  }

  private var settingsSheetBinding: Binding<SettingsPage?> {
    Binding(
      get: { environment.settingsSheet },
      set: { environment.settingsSheet = $0 }
    )
  }

  private func sendCurrentText() {
    let outgoing = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !outgoing.isEmpty else { return }
    composerText = ""

    Task {
      if environment.notificationManager.authorizationStatus == .notDetermined {
        _ = await environment.notificationManager.requestAuthorization()
      }
      await orchestrator.sendMessage(outgoing, source: .chat)
    }
  }
}
