import Foundation

/// One measurement of a scrolling list.
public struct ScrollSample: Equatable, Sendable {
  public let offset: Double
  public let contentHeight: Double
  public let viewportHeight: Double

  public init(offset: Double, contentHeight: Double, viewportHeight: Double) {
    self.offset = offset
    self.contentHeight = contentHeight
    self.viewportHeight = viewportHeight
  }

  var distanceFromBottom: Double { contentHeight - (offset + viewportHeight) }
}

/// Decides if the live draft follows the newest text.
///
/// New text moves the bottom away from the reader, so "not at the bottom" does
/// not mean that the reader scrolled. Only the direction of the offset tells
/// that. A shorter text can move the offset up by itself, so a change that
/// makes the text shorter is ignored.
public enum ScrollFollowRule {
  public static let bottomThreshold = 40.0

  public static func next(follow: Bool, previous: ScrollSample, current: ScrollSample) -> Bool {
    guard current.contentHeight >= previous.contentHeight else { return follow }
    let isAtBottom = current.distanceFromBottom <= bottomThreshold
    if follow {
      return !(current.offset < previous.offset && !isAtBottom)
    }
    return current.offset > previous.offset && isAtBottom
  }
}
