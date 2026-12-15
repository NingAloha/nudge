import AVFoundation
import Foundation
import Observation
import Speech

/// 管理语音输入权限和录音会话。会话结束后忽略迟到的识别结果。
@MainActor
@Observable
final class SpeechInputService {
  var isRecording: Bool = false
  var transcript: String = ""
  var errorMessage: String?

  private var tapInstalled = false
  private var sessionID: UUID?
  private var requestingPermission = false
  private let audioEngine = AVAudioEngine()
  private let speechRecognizer: SFSpeechRecognizer?
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?

  init(locale: Locale = Locale(identifier: "zh-CN")) {
    self.speechRecognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer()
  }

  func requestPermissions() async -> Bool {
    let speechStatus = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status)
      }
    }
    guard speechStatus == .authorized else {
      errorMessage = "请在系统设置中允许 Nudge 使用语音识别。"
      return false
    }

    #if os(iOS)
      let micGranted = await AVAudioApplication.requestRecordPermission()
    #else
      let micGranted = await AVCaptureDevice.requestAccess(for: .audio)
    #endif

    if !micGranted {
      errorMessage = "请在系统设置中允许 Nudge 使用麦克风。"
    }
    return micGranted
  }

  func startRecording() async {
    guard !isRecording, !requestingPermission else { return }
    requestingPermission = true
    defer { requestingPermission = false }
    errorMessage = nil

    let permissionID = UUID()
    sessionID = permissionID
    let authorized = await requestPermissions()
    guard sessionID == permissionID, authorized else { return }

    guard let speechRecognizer, speechRecognizer.isAvailable else {
      errorMessage = "当前语音识别服务不可用。"
      return
    }

    stopRecording()

    do {
      #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
      #endif

      let id = UUID()
      sessionID = id
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.shouldReportPartialResults = true
      self.recognitionRequest = request

      let inputNode = audioEngine.inputNode
      let recordingFormat = inputNode.outputFormat(forBus: 0)
      guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
        errorMessage = "没有可用的音频输入，请检查麦克风。"
        stopRecording()
        return
      }
      try inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: recordingFormat) {
        [weak self] buffer, _ in
        Task { @MainActor [weak self] in
          guard let self, self.sessionID == id else { return }
          self.recognitionRequest?.append(AVAudioPCMBuffer(copying: buffer))
        }
      }
      tapInstalled = true

      audioEngine.prepare()
      try audioEngine.start()
      isRecording = true

      recognitionTask = speechRecognizer.recognitionTask(with: request) {
        [weak self] result, error in
        let formattedText = result?.bestTranscription.formattedString
        let isFinal = result?.isFinal ?? false
        let errorDesc = error?.localizedDescription

        Task { @MainActor [weak self] in
          guard let self, self.sessionID == id else { return }
          if let formattedText {
            self.transcript = formattedText
          }
          if isFinal || errorDesc != nil {
            if let errorDesc, self.isRecording {
              self.errorMessage = errorDesc
            }
            self.stopRecording()
          }
        }
      }
    } catch {
      errorMessage = "无法启动语音输入：\(error.localizedDescription)"
      stopRecording()
    }
  }

  func stopRecording() {
    sessionID = nil
    if audioEngine.isRunning { audioEngine.stop() }
    if tapInstalled {
      audioEngine.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
    isRecording = false

    #if os(iOS)
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
  }
}
