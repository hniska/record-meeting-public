import Foundation

/// Whether the on-device model can clean up the live draft right now, and
/// when not, why - shown as the caption under the Settings toggle. A plain
/// value type with no framework import, so Settings and `LiveCleaner`
/// compile on any SDK; only the App target's `FoundationModelRefiner` needs
/// to weak-link `FoundationModels` and check `#available(macOS 26.0, *)`.
public enum CleanupAvailability: Equatable, Sendable {
  case ready
  case needsNewerOS
  case appleIntelligenceOff
  case modelNotReady
  case deviceNotEligible
  case languageUnsupported(String)

  public var explanation: String {
    switch self {
    case .ready:
      return "Ready."
    case .needsNewerOS:
      return "Needs macOS 26 or later."
    case .appleIntelligenceOff:
      return "Turn on Apple Intelligence in System Settings."
    case .modelNotReady:
      return "The on-device model is still downloading."
    case .deviceNotEligible:
      return "This Mac cannot run the on-device model."
    case .languageUnsupported(let language):
      return "\(language) is not supported by the on-device model."
    }
  }
}
