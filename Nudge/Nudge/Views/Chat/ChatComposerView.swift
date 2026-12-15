import Foundation
import SwiftUI

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// 底部零摩擦单输入框：支持文字、语音实时听写、macOS Enter 发送 / Shift+Enter 换行
struct ChatComposerView: View {
  @Environment(AppEnvironment.self) private var environment

  @Binding var text: String
  let isProcessing: Bool
  var isCompact: Bool = false
  let onSend: () -> Void

  @FocusState private var isInputFocused: Bool
  @State private var textBeforeRecording: String = ""

  private var speechService: SpeechInputService {
    environment.speechInputService
  }

  private var canSend: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isProcessing
  }

  var body: some View {
    VStack(spacing: 8) {
      if let speechError = speechService.errorMessage, !speechError.isEmpty {
        speechPermissionBanner(message: speechError)
      }

      if speechService.isRecording {
        HStack(spacing: 8) {
          Circle()
            .fill(Color.accentColor)
            .frame(width: 7, height: 7)
          Text("正在听你说… 再点一次麦克风结束")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.horizontal, 14)
      }

      HStack(alignment: .bottom, spacing: 8) {
        Button {
          toggleSpeechInput()
        } label: {
          Image(systemName: speechService.isRecording ? "stop.circle.fill" : "mic")
            .font(.system(size: isCompact ? 17 : 19))
            .foregroundStyle(speechService.isRecording ? Color.accentColor : .secondary)
            #if os(iOS)
              .frame(width: 44, height: 44)
            #else
              .frame(width: 30, height: 30)
            #endif
            .contentShape(Rectangle())
            .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(speechService.isRecording ? "停止听写" : "语音输入")
        .help(speechService.isRecording ? "停止听写" : "语音输入")

        TextField("随想随说…", text: $text, axis: .vertical)
          .textFieldStyle(.plain)
          .font(isCompact ? .callout : .body)
          .lineLimit(1...5)
          .focused($isInputFocused)
          #if os(macOS)
            .onKeyPress(keys: [.return], phases: [.down]) { press in
              if press.modifiers.contains(.shift) {
                text.append("\n")
                return .handled
              }
              triggerSendIfPossible()
              return .handled
            }
          #endif
          #if os(iOS)
            .padding(.vertical, 11)
          #else
            .padding(.vertical, 6)
          #endif

        Button {
          triggerSendIfPossible()
        } label: {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: isCompact ? 24 : 26))
            #if os(iOS)
              .frame(width: 44, height: 44)
              .contentShape(Rectangle())
            #endif
            .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.35))
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .accessibilityLabel("发送")
        .help("发送 (Return)")
      }
      .padding(.horizontal, isCompact ? 10 : 12)
      .padding(.vertical, isCompact ? 6 : 8)
      .background(
        .ultraThinMaterial,
        in: RoundedRectangle(cornerRadius: isCompact ? 18 : 22, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: isCompact ? 18 : 22, style: .continuous)
          .strokeBorder(
            isInputFocused ? Color.accentColor.opacity(0.38) : Color.primary.opacity(0.09),
            lineWidth: 1)
      }
    }
    .onChange(of: environment.composerFocusRequestID) { _, _ in
      isInputFocused = true
    }
    .onChange(of: environment.dataResetID) { _, _ in textBeforeRecording = "" }
    .onChange(of: speechService.transcript) { _, newTranscript in
      guard speechService.isRecording, !newTranscript.isEmpty else { return }
      if textBeforeRecording.isEmpty {
        text = newTranscript
      } else {
        let separator =
          textBeforeRecording.hasSuffix(" ") || textBeforeRecording.hasSuffix("\n") ? "" : " "
        text = textBeforeRecording + separator + newTranscript
      }
    }
  }

  private func triggerSendIfPossible() {
    guard canSend else { return }
    if speechService.isRecording {
      speechService.stopRecording()
    }
    HapticsManager.lightTap()
    onSend()
  }

  private func toggleSpeechInput() {
    HapticsManager.selection()
    if speechService.isRecording {
      speechService.stopRecording()
    } else {
      textBeforeRecording = text.trimmingCharacters(in: .whitespacesAndNewlines)
      speechService.transcript = ""
      Task {
        await speechService.startRecording()
      }
    }
  }

  private func speechPermissionBanner(message: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "mic.slash")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(message)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)
      Spacer()
      Button("去设置") {
        openPrivacySettings()
      }
      .font(.caption.weight(.medium))
      .buttonStyle(.borderless)

      Button {
        speechService.errorMessage = nil
      } label: {
        Image(systemName: "xmark")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  private func openPrivacySettings() {
    #if os(macOS)
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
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
