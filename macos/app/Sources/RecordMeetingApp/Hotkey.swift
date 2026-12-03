import Carbon.HIToolbox
import Foundation
import RecordMeetingCore

/// Global hotkey using Carbon's RegisterEventHotKey. Works while another
/// app is focused, including fullscreen apps — unlike NSEvent's global
/// monitor, this fires reliably without Accessibility/Input-Monitoring
/// permission prompts.
final class HotkeyManager {
  var onFire: (() -> Void)?

  private var hotKeyRef: EventHotKeyRef?
  private var eventHandler: EventHandlerRef?
  private static let signature: OSType = OSType(bytes: "rcmt")
  private static let id: UInt32 = 1

  init() {
    installHandler()
  }

  deinit {
    if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
    if let h = eventHandler { RemoveEventHandler(h) }
  }

  func register(keyCode: UInt32, modifiers: UInt32) {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
    let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.id)
    let status = RegisterEventHotKey(
      keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef
    )
    if status != noErr {
      Log.error(.app, "RegisterEventHotKey failed with status \(status)")
    }
  }

  private func installHandler() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                             eventKind: UInt32(kEventHotKeyPressed))
    let callback: EventHandlerUPP = { _, eventRef, userData -> OSStatus in
      guard let eventRef, let userData else { return noErr }
      var hk = EventHotKeyID()
      GetEventParameter(eventRef,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hk)
      if hk.signature == HotkeyManager.signature && hk.id == HotkeyManager.id {
        let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async { manager.onFire?() }
      }
      return noErr
    }
    InstallEventHandler(
      GetApplicationEventTarget(),
      callback,
      1,
      &spec,
      Unmanaged.passUnretained(self).toOpaque(),
      &eventHandler
    )
  }
}

private extension OSType {
  init(bytes string: StaticString) {
    precondition(string.utf8CodeUnitCount == 4)
    let p = string.utf8Start
    self = (OSType(p[0]) << 24) | (OSType(p[1]) << 16) | (OSType(p[2]) << 8) | OSType(p[3])
  }
}
