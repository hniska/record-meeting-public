import Foundation

/// What `LiveCleaner.start(source:isPaused:language:destination:)` does to
/// the running decision map, modelled on `LiveTierSwitch.plan`: a call with
/// the same destination as before is a mid-recording resume (toggling
/// cleanup off and on keeps the work); any other call - a different
/// destination, or none yet - is a new recording and starts clean.
public enum CleanupSession {
  public enum Action: Equatable, Sendable {
    case resume
    case reset
  }

  /// `hasDecisions` only matters when the destination is unchanged: with
  /// nothing decided yet there is nothing to preserve, so it reads the same
  /// as starting clean.
  public static func plan(current: URL?, requested: URL, hasDecisions: Bool) -> Action {
    guard let current, current == requested else { return .reset }
    return hasDecisions ? .resume : .reset
  }
}
