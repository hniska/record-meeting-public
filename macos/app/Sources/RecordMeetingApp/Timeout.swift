import Foundation

/// Runs `work`, or gives up after `seconds` and returns nil. The abandoned
/// task is left to finish on its own rather than blocking the caller.
///
/// Lifted out of `LiveTranscriptStore` so `LiveCleaner` can reuse it for the
/// on-device model calls (a tick and the final pass have different budgets)
/// without a second copy of the same task-group dance.
func withTimeout<T: Sendable>(
  _ seconds: TimeInterval, _ work: @escaping @Sendable () async -> T
) async -> T? {
  await withTaskGroup(of: T?.self) { group in
    group.addTask { await work() }
    group.addTask {
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      return nil
    }
    let first = await group.next() ?? nil
    group.cancelAll()
    return first
  }
}
