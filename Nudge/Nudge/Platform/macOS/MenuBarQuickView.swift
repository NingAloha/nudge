#if os(macOS)
  import AppKit
  import Foundation
  import SwiftData
  import SwiftUI

  /// macOS 顶部菜单栏动态标签：显示当前最紧迫的一条待办短句，空闲时仅显示简洁图标
  struct MenuBarLabelView: View {
    @Query(sort: \NudgeItem.createdAt) private var items: [NudgeItem]

    private var topFocusItem: NudgeItem? {
      items
        .filter { $0.isActiveAction }
        .sorted(by: NudgeItem.mirrorUrgencyComparator)
        .first
    }

    var body: some View {
      HStack(spacing: 5) {
        Image(systemName: "bubble.left.and.text.bubble.right.fill")

        if let focus = topFocusItem {
          Text(labelText(for: focus))
            .font(.caption)
        }
      }
    }

    private func labelText(for item: NudgeItem) -> String {
      let clipped = String(item.content.prefix(12))
      let suffix = item.content.count > 12 ? "…" : ""
      if let targetDate = item.targetDate {
        let time = Self.timeFormatter.string(from: targetDate)
        return "\(time) \(clipped)\(suffix)"
      }
      return "\(clipped)\(suffix)"
    }

    private static let timeFormatter: DateFormatter = {
      let df = DateFormatter()
      df.locale = Locale(identifier: "zh_CN")
      df.dateFormat = "HH:mm"
      return df
    }()
  }

  /// macOS MenuBarExtra 迷你交互浮窗：随时看今日时间镜 + 随手记一句
  struct MenuBarQuickView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \ChatMessage.createdAt) private var messages: [ChatMessage]
    @Query(sort: \NudgeItem.createdAt) private var items: [NudgeItem]

    @State private var composerText: String = ""
    @State private var isMirrorExpanded: Bool = true

    private var orchestrator: NudgeOrchestrator {
      environment.orchestrator
    }

    private var itemsByID: [UUID: NudgeItem] {
      Dictionary(
        items
          .filter { !$0.isDeleted && $0.modelContext != nil }
          .map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
      )
    }

    private var recentMessages: [ChatMessage] {
      Array(messages.filter { !$0.isDeleted && $0.modelContext != nil }.suffix(4))
    }

    var body: some View {
      VStack(spacing: 0) {
        headerBar

        Divider()

        VStack(spacing: 8) {
          TodayMirrorHeaderView(
            items: items,
            isExpanded: $isMirrorExpanded,
            isCompact: true,
            onClear: { orchestrator.toggleTrash($0) },
            onCorrect: { orchestrator.correctFootprint($0, source: .menuBar) }
          ) { item in
            orchestrator.toggleCompletion(for: item)
          }

          if !environment.settingsStore.isConfigured {
            HStack {
              Text("请先在主窗口设置 API Key")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              Button("打开设置") {
                openMainWindowAndSettings()
              }
              .font(.caption)
              .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
              Color.primary.opacity(0.05),
              in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)

        ChatTimelineView(
          messages: recentMessages,
          itemsByID: itemsByID,
          isProcessing: orchestrator.isProcessing,
          isCompact: true,
          onSelectSuggestion: { suggestion in
            composerText = suggestion
            environment.requestComposerFocus()
          },
          onRetryMessage: { failed in
            Task {
              await orchestrator.retryFailedMessage(failed)
            }
          }
        )

        ChatComposerView(
          text: $composerText,
          isProcessing: orchestrator.isProcessing,
          isCompact: true
        ) {
          sendQuickMessage()
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 12)
      }
      .frame(width: 360, height: 470)
      .onChange(of: environment.dataResetID) { _, _ in
        composerText = ""
        isMirrorExpanded = false
      }
      .onAppear {
        environment.onOpenMainWindow = { [openWindow] in
          openWindow(id: "main")
        }
      }
    }

    private var headerBar: some View {
      HStack {
        Text("Nudge")
          .font(.headline)

        Spacer()

        Button {
          openMainWindow()
        } label: {
          Label("主窗口", systemImage: "macwindow")
            .font(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
    }

    private func sendQuickMessage() {
      let outgoing = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !outgoing.isEmpty else { return }
      composerText = ""

      Task {
        await orchestrator.sendMessage(outgoing, source: .menuBar)
      }
    }

    private func openMainWindow() {
      dismiss()
      environment.activateMainWindowAndFocusComposer()
    }

    private func openMainWindowAndSettings() {
      dismiss()
      environment.activateMainWindowAndFocusComposer()
      environment.settingsSheet = .model
    }
  }
#endif
