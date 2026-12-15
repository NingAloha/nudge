import Foundation

nonisolated struct AgendaSnapshot: Codable, Equatable, Sendable {
  struct Row: Codable, Equatable, Sendable {
    let title: String
    let time: Date?
  }

  let count: Int
  let rows: [Row]
  static let kind = "NudgeAgenda"
  static let key = "agenda.v1"
  static var defaults: UserDefaults? {
    #if os(macOS)
      UserDefaults(suiteName: "7MU3FCVZ73.com.ningaloha.Nudge.widget")
    #elseif os(iOS)
      UserDefaults(suiteName: "group.com.ningaloha.Nudge.widget")
    #else
      nil
    #endif
  }

  static func load() -> Self? {
    guard let data = defaults?.data(forKey: key) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}
