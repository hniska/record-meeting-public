import Foundation

/// Turns one model answer into decisions, per `CleanupPlan.Batch` sent.
public enum CleanupBatch {
  /// A wrong line count means the whole batch is discarded - an empty map,
  /// not a partial one, because there is no reliable way to say which answer
  /// line belongs to which key. Otherwise every key in the batch gets a
  /// decision, `.cleaned` or `.rejected`, by running it through
  /// `CleanupGuard`. The caller merges this into the running decision map,
  /// key by key, so a `.rejected` here overwrites an earlier `.cleaned` for
  /// the same key - closing the stale-overlay hole where a later rejection
  /// could otherwise leave an old cleaned line resurfacing.
  public static func apply(batch: CleanupPlan.Batch, answer: [String]) -> [CleanupKey: CleanupDecision] {
    guard answer.count == batch.keys.count else { return [:] }
    var decisions: [CleanupKey: CleanupDecision] = [:]
    for i in batch.keys.indices {
      let key = batch.keys[i]
      let raw = batch.lines[i]
      if let accepted = CleanupGuard.accept(raw: raw, cleaned: answer[i]) {
        decisions[key] = .cleaned(text: accepted, from: raw)
      } else {
        decisions[key] = .rejected(from: raw)
      }
    }
    return decisions
  }
}
