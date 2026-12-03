import CoreAudio
import Darwin
import Foundation

/// Tells if an app other than this one has its audio output running.
///
/// `CaptureHealth` uses this to decide if silent system audio is a fault. In a
/// meeting with all people in the room, no app plays audio, and silence is
/// correct. When a call app has its output running and the tap still gets
/// nothing, the permission or the tap is the problem.
///
/// "Output running" is not the same as "sound": a call app keeps its output
/// running while nobody talks. That is why `CaptureHealth` still waits a long
/// time before it shows a line.
enum OtherAppAudio {
  /// The process objects that Core Audio knows. macOS 14.2 and later, the
  /// same as the deployment target and the process tap.
  static func isPlaying(excluding ownPID: pid_t = getpid()) -> Bool {
    for process in processObjects() {
      guard let pid = readUInt32(process, kAudioProcessPropertyPID).map({ pid_t(bitPattern: $0) }),
        pid != ownPID
      else { continue }
      if readUInt32(process, kAudioProcessPropertyIsRunningOutput) == 1 { return true }
    }
    return false
  }

  /// The bundle IDs of the processes that have output running. For the log.
  static func playingBundleIDs(excluding ownPID: pid_t = getpid()) -> [String] {
    processObjects().compactMap { process in
      guard let pid = readUInt32(process, kAudioProcessPropertyPID).map({ pid_t(bitPattern: $0) }),
        pid != ownPID,
        readUInt32(process, kAudioProcessPropertyIsRunningOutput) == 1
      else { return nil }
      return readString(process, kAudioProcessPropertyBundleID) ?? "pid \(pid)"
    }
  }

  private static func processObjects() -> [AudioObjectID] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
    else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
      return []
    }
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
  }

  private static func readUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector)
    -> UInt32?
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value
  }

  private static func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector)
    -> String?
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
      let string = value?.takeRetainedValue()
    else { return nil }
    let result = string as String
    return result.isEmpty ? nil : result
  }
}
