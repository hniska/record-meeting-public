import Combine
import Foundation

/// The parts of a recording that move many times a second: the elapsed clock
/// (once a second) and the two level meters (ten times a second, one per mixed
/// audio buffer).
///
/// They live here, apart from `Recorder`, for one reason: `MenuBarExtra`
/// rebuilds its menu whenever an object the menu observes publishes, and a
/// rebuild closes the menu the user is pointing at. Anything the menu observes
/// must therefore stay quiet during a recording. Only the floating panel and
/// the menu-bar label observe this object.
///
/// The clock counts unpaused time only. `now` is injectable so the pause
/// arithmetic can be tested without waiting.
@MainActor
public final class RecordingMeters: ObservableObject {
  @Published public private(set) var elapsed: TimeInterval = 0
  @Published public private(set) var mic: Float = 0
  @Published public private(set) var system: Float = 0
  /// A capture problem for the panel. Here and not on `Recorder`, because the
  /// menu observes `Recorder` and a publish closes an open menu.
  @Published public private(set) var captureWarning: CaptureWarning?

  /// Total time across all unpaused segments before the current one.
  private var accumulated: TimeInterval = 0
  /// Start of the current unpaused segment. `nil` while paused or stopped.
  private var segmentStartedAt: Date?
  private let now: () -> Date

  public init(now: @escaping () -> Date = Date.init) {
    self.now = now
  }

  public var elapsedString: String { ElapsedFormat.string(from: elapsed) }

  public func start() {
    accumulated = 0
    segmentStartedAt = now()
    elapsed = 0
    mic = 0
    system = 0
    captureWarning = nil
  }

  public func pause() {
    if let started = segmentStartedAt {
      accumulated += now().timeIntervalSince(started)
    }
    segmentStartedAt = nil
    elapsed = accumulated
    mic = 0
    system = 0
  }

  public func resume() {
    segmentStartedAt = now()
  }

  /// Called from the once-a-second timer. Does nothing while paused.
  public func tick() {
    guard let started = segmentStartedAt else { return }
    elapsed = accumulated + now().timeIntervalSince(started)
  }

  public func stop() {
    accumulated = 0
    segmentStartedAt = nil
    elapsed = 0
    mic = 0
    system = 0
    captureWarning = nil
  }

  /// Called once a second, so an unchanged value does not publish.
  public func setCaptureWarning(_ warning: CaptureWarning?) {
    guard warning != captureWarning else { return }
    captureWarning = warning
  }

  public func setLevels(mic: Float, system: Float) {
    self.mic = mic
    self.system = system
  }
}
