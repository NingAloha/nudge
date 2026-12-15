import Foundation

#if os(iOS)
  import UIKit
#endif

/// 双端统一的轻量触感反馈（macOS 端为空操作）
@MainActor
enum HapticsManager {
  static func lightTap() {
    #if os(iOS)
      let generator = UIImpactFeedbackGenerator(style: .light)
      generator.impactOccurred()
    #endif
  }

  static func success() {
    #if os(iOS)
      let generator = UINotificationFeedbackGenerator()
      generator.notificationOccurred(.success)
    #endif
  }

  static func selection() {
    #if os(iOS)
      let generator = UISelectionFeedbackGenerator()
      generator.selectionChanged()
    #endif
  }
}
