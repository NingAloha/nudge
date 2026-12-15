#if os(macOS)
  import AppKit
  import Carbon
  import Foundation
  import Observation

  private nonisolated final class HotKeyCallbackBox: @unchecked Sendable {
    var onTrigger: (@Sendable () -> Void)?
  }

  /// 沙盒兼容的 macOS 全局快捷键管理器（默认 Option + Space）
  @MainActor
  @Observable
  final class GlobalHotKeyManager {
    private static let signature: OSType = 0x4E444745  // "NDGE"
    private static let hotKeyID: UInt32 = 1

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let callbackBox = HotKeyCallbackBox()

    var isRegistered: Bool = false
    var onHotKeyPressed: (@MainActor () -> Void)?

    func setEnabled(_ enabled: Bool) {
      if enabled {
        register()
      } else {
        unregister()
      }
    }

    func register() {
      guard !isRegistered else { return }

      callbackBox.onTrigger = { [weak self] in
        Task { @MainActor [weak self] in
          self?.onHotKeyPressed?()
        }
      }

      var eventSpec = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard),
        eventKind: UInt32(kEventHotKeyPressed)
      )

      let userData = Unmanaged.passUnretained(callbackBox).toOpaque()
      let handlerStatus = InstallEventHandler(
        GetApplicationEventTarget(),
        { _, eventRef, userData in
          guard let eventRef, let userData else {
            return OSStatus(eventNotHandledErr)
          }
          var hotKeyID = EventHotKeyID()
          let status = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
          )
          guard status == noErr,
            hotKeyID.signature == GlobalHotKeyManager.signature,
            hotKeyID.id == GlobalHotKeyManager.hotKeyID
          else {
            return OSStatus(eventNotHandledErr)
          }

          let box = Unmanaged<HotKeyCallbackBox>.fromOpaque(userData).takeUnretainedValue()
          box.onTrigger?()
          return noErr
        },
        1,
        &eventSpec,
        userData,
        &eventHandlerRef
      )

      guard handlerStatus == noErr else {
        eventHandlerRef = nil
        return
      }

      let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
      let registerStatus = RegisterEventHotKey(
        UInt32(kVK_Space),
        UInt32(optionKey),
        id,
        GetApplicationEventTarget(),
        0,
        &hotKeyRef
      )

      if registerStatus == noErr {
        isRegistered = true
      } else {
        if let eventHandlerRef {
          RemoveEventHandler(eventHandlerRef)
          self.eventHandlerRef = nil
        }
        hotKeyRef = nil
      }
    }

    func unregister() {
      if let hotKeyRef {
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
      }
      if let eventHandlerRef {
        RemoveEventHandler(eventHandlerRef)
        self.eventHandlerRef = nil
      }
      isRegistered = false
    }
  }
#endif
