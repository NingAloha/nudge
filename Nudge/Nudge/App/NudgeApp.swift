import SwiftData
import SwiftUI

#if !NUDGE_TRIALS
  @main
  struct NudgeApp: App {
    @State private var environment: AppEnvironment?

    init() {
      if let (store, sync) = try? CloudSync.open() {
        _environment = State(initialValue: AppEnvironment(modelContainer: store, sync: sync))
      }
    }

    @ViewBuilder private func content<Content: View>(@ViewBuilder _ view: () -> Content)
      -> some View
    {
      if let environment {
        view().environment(environment).modelContainer(environment.modelContainer)
      } else if CloudSync.cloudRequested {
        ContentUnavailableView {
          Label("无法打开同步数据库", systemImage: "icloud.slash")
        } description: {
          Text("原有数据未删除。可以重试，或关闭同步并尝试打开本地副本。")
        } actions: {
          Button("重试") { retryOpen() }
          Button("关闭同步，使用本地数据") {
            CloudSync.recoverLocally()
            retryOpen()
          }
        }
      } else {
        ContentUnavailableView(
          "暂时无法打开本地数据", systemImage: "externaldrive.badge.exclamationmark",
          description: Text("原有文件已保留。请检查可用空间并重新打开 Nudge。"))
      }
    }

    private func retryOpen() {
      if let (store, sync) = try? CloudSync.open() {
        environment = AppEnvironment(modelContainer: store, sync: sync)
      }
    }

    var body: some Scene {
      #if os(macOS)
        Window("Nudge", id: "main") {
          content { RootChatView() }.frame(minWidth: 420, minHeight: 560)
        }
        .defaultSize(width: 520, height: 740)

        MenuBarExtra {
          content { MenuBarQuickView() }
        } label: {
          MenuBarLabelView()
        }
        .menuBarExtraStyle(.window)

        Settings {
          content { SettingsView(isSheet: false) }.frame(width: 480)
        }
      #else
        WindowGroup {
          content { RootChatView() }
        }
      #endif
    }
  }
#endif
