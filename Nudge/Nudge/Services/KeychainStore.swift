import Foundation
import Security

/// 通用的 macOS / iOS Keychain 封装，用于安全存储 API Key
nonisolated final class KeychainStore: Sendable {
  private let service: String
  private let account: String

  init(
    service: String = "com.ningaloha.Nudge",
    account: String = "ai.apiKey"
  ) {
    self.service = service
    self.account = account
  }

  func readAPIKey() -> String {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]

    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess,
      let data = result as? Data,
      let string = String(data: data, encoding: .utf8)
    else {
      return ""
    }
    return string
  }

  func saveAPIKey(_ apiKey: String) {
    let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      deleteAPIKey()
      return
    }

    let data = Data(trimmed.utf8)
    let baseQuery: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]

    let attributesToUpdate: [CFString: Any] = [
      kSecValueData: data
    ]

    let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
    if updateStatus == errSecItemNotFound {
      var addQuery = baseQuery
      addQuery[kSecValueData] = data
      SecItemAdd(addQuery as CFDictionary, nil)
    }
  }

  @discardableResult
  func deleteAPIKey() -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let result = SecItemDelete(query as CFDictionary)
    return result == errSecSuccess || result == errSecItemNotFound
  }
}
