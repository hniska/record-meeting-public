import Foundation

/// Rewrites a batch of live-draft lines - fillers and false starts removed,
/// punctuation and capitals corrected. The FoundationModels-backed
/// implementation lives in the App target, not here (see CLAUDE.md on the
/// macOS-26-only framework boundary); `StubTextRefiner` drives tests.
public protocol TextRefiner: Sendable {
  /// One cleaned line per input line, same order, same count. A thrown error
  /// (a refusal, a timeout, anything) is the caller's problem to retry or
  /// give up on - `CleanupPlan`/`CleanupBatch` decide that, this protocol
  /// only describes the one call.
  func refine(lines: [String], language: String?, template: String) async throws -> [String]
}
