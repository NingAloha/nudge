import Foundation
import Observation

/// 应用设置存储：非敏感配置存 UserDefaults，API Key 存 Keychain
@MainActor
@Observable
final class SettingsStore {
  private enum Keys {
    static let localImages = "nudge.ai.localImages"
    static let selectedPreset = "nudge.ai.selectedPreset"
    static let baseURL = "nudge.ai.baseURL"
    static let model = "nudge.ai.model"
    static let preferStructuredOutputs = "nudge.ai.preferStructuredOutputs"
    static let globalHotKeyEnabled = "nudge.macos.globalHotKeyEnabled"
  }

  private let userDefaults: UserDefaults
  private let keychain: KeychainStore

  var localImages: Bool {
    didSet { userDefaults.set(localImages, forKey: Keys.localImages) }
  }

  var imageConfiguration: AIClientConfiguration? {
    guard !localImages, isConfigured else { return nil }
    return makeClientConfiguration(timeoutInterval: 45)
  }

  var selectedPreset: AIProviderPreset {
    didSet {
      userDefaults.set(selectedPreset.rawValue, forKey: Keys.selectedPreset)
    }
  }

  var baseURL: String {
    didSet {
      userDefaults.set(baseURL, forKey: Keys.baseURL)
    }
  }

  var model: String {
    didSet {
      userDefaults.set(model, forKey: Keys.model)
    }
  }

  @ObservationIgnored private var resettingKey = false
  var apiKey: String {
    didSet {
      if !resettingKey { keychain.saveAPIKey(apiKey) }
    }
  }

  var preferStructuredOutputs: Bool {
    didSet {
      userDefaults.set(preferStructuredOutputs, forKey: Keys.preferStructuredOutputs)
    }
  }

  var globalHotKeyEnabled: Bool {
    didSet {
      userDefaults.set(globalHotKeyEnabled, forKey: Keys.globalHotKeyEnabled)
    }
  }

  init(
    userDefaults: UserDefaults = .standard,
    keychain: KeychainStore = KeychainStore()
  ) {
    self.userDefaults = userDefaults
    self.keychain = keychain
    self.localImages = userDefaults.bool(forKey: Keys.localImages)

    let presetRaw =
      userDefaults.string(forKey: Keys.selectedPreset) ?? AIProviderPreset.openai.rawValue
    let initialPreset = AIProviderPreset(rawValue: presetRaw) ?? .openai

    self.selectedPreset = initialPreset
    self.baseURL = userDefaults.string(forKey: Keys.baseURL) ?? initialPreset.defaultBaseURL
    self.model = userDefaults.string(forKey: Keys.model) ?? initialPreset.defaultModel
    if userDefaults.object(forKey: Keys.preferStructuredOutputs) != nil {
      self.preferStructuredOutputs = userDefaults.bool(forKey: Keys.preferStructuredOutputs)
    } else {
      self.preferStructuredOutputs = initialPreset.prefersStrictJSONSchema
    }
    if userDefaults.object(forKey: Keys.globalHotKeyEnabled) != nil {
      self.globalHotKeyEnabled = userDefaults.bool(forKey: Keys.globalHotKeyEnabled)
    } else {
      self.globalHotKeyEnabled = true
    }
    self.apiKey = keychain.readAPIKey()
  }

  /// 切换内置端点预设（OpenAI / DeepSeek / OpenRouter / 自定义）
  func applyPreset(_ preset: AIProviderPreset) {
    selectedPreset = preset
    if preset != .custom {
      baseURL = preset.defaultBaseURL
      model = preset.defaultModel
      preferStructuredOutputs = preset.prefersStrictJSONSchema
    }
  }

  func resetPreferences() -> Bool {
    guard keychain.deleteAPIKey() else { return false }
    resettingKey = true
    apiKey = ""
    resettingKey = false
    localImages = false
    applyPreset(.openai)
    globalHotKeyEnabled = true
    return true
  }

  var isConfigured: Bool {
    let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmedURL.isEmpty && !trimmedModel.isEmpty && !trimmedKey.isEmpty
  }

  func makeClientConfiguration(timeoutInterval: TimeInterval = 30) -> AIClientConfiguration {
    AIClientConfiguration(
      baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
      apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
      model: model.trimmingCharacters(in: .whitespacesAndNewlines),
      preferStructuredOutputs: preferStructuredOutputs,
      timeoutInterval: timeoutInterval
    )
  }
}

extension SettingsStore: AgentSettings {}
