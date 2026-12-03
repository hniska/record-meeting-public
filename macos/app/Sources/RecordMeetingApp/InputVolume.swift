import CoreAudio
import Foundation

/// The macOS input volume of the default input device: the slider in System
/// Settings › Sound › Input. `MicrophoneCapture` records from that device.
///
/// Many devices have one main volume control. Some have one per channel and no
/// main one, so this reads channel 1 and sets every channel that has a control.
/// Some USB microphones have no control at all; then `settable` is false, and
/// the panel opens the Sound settings instead.
enum InputVolume {
  struct Reading {
    let volume: Float?
    let settable: Bool
  }

  static func read() -> Reading {
    guard let device = defaultInputDevice() else { return Reading(volume: nil, settable: false) }
    for element in elements(of: device) {
      var address = volumeAddress(element)
      var settable: DarwinBoolean = false
      guard AudioObjectHasProperty(device, &address),
        AudioObjectIsPropertySettable(device, &address, &settable) == noErr
      else { continue }
      var value: Float32 = 0
      var size = UInt32(MemoryLayout<Float32>.size)
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
        continue
      }
      return Reading(volume: value, settable: settable.boolValue)
    }
    return Reading(volume: nil, settable: false)
  }

  /// Sets the input volume, 0 to 1. True when at least one control took it.
  @discardableResult
  static func set(_ volume: Float) -> Bool {
    guard let device = defaultInputDevice() else { return false }
    var value = Float32(min(max(volume, 0), 1))
    // The main control when there is one, else each channel control.
    var main = volumeAddress(kAudioObjectPropertyElementMain)
    if AudioObjectHasProperty(device, &main) {
      return AudioObjectSetPropertyData(
        device, &main, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }
    var any = false
    for element in channelElements(of: device) {
      var address = volumeAddress(element)
      guard AudioObjectHasProperty(device, &address) else { continue }
      if AudioObjectSetPropertyData(
        device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
      {
        any = true
      }
    }
    return any
  }

  private static func defaultInputDevice() -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
      device != kAudioObjectUnknown
    else { return nil }
    return device
  }

  private static func volumeAddress(_ element: AudioObjectPropertyElement)
    -> AudioObjectPropertyAddress
  {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar,
      mScope: kAudioDevicePropertyScopeInput,
      mElement: element)
  }

  /// The main element first, then the channels.
  private static func elements(of device: AudioDeviceID) -> [AudioObjectPropertyElement] {
    [kAudioObjectPropertyElementMain] + channelElements(of: device)
  }

  /// Channels 1 and 2: enough for every microphone a meeting uses.
  private static func channelElements(of device: AudioDeviceID) -> [AudioObjectPropertyElement] {
    [1, 2]
  }
}
