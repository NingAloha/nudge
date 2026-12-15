import Foundation
import SwiftData
import WidgetKit

@MainActor
enum AgendaPublisher {
  static func clear() {
    AgendaSnapshot.defaults?.removeObject(forKey: AgendaSnapshot.key)
    WidgetCenter.shared.reloadTimelines(ofKind: AgendaSnapshot.kind)
  }

  static func refresh(_ context: ModelContext) {
    guard let items = try? context.fetch(FetchDescriptor<NudgeItem>()) else { return }
    let active = items.filter(\.isActiveAction).sorted {
      let a = $0.reminderDate ?? $0.targetDate ?? .distantFuture
      let b = $1.reminderDate ?? $1.targetDate ?? .distantFuture
      return a == b ? $0.createdAt < $1.createdAt : a < b
    }
    let snapshot = AgendaSnapshot(
      count: active.count,
      rows: active.prefix(3).map {
        .init(title: String($0.content.prefix(120)), time: $0.reminderDate ?? $0.targetDate)
      })
    guard AgendaSnapshot.load() != snapshot, let data = try? JSONEncoder().encode(snapshot),
      let defaults = AgendaSnapshot.defaults
    else { return }
    defaults.set(data, forKey: AgendaSnapshot.key)
    WidgetCenter.shared.reloadTimelines(ofKind: AgendaSnapshot.kind)
  }
}
