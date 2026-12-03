import Foundation
import os

/// One slice of mixed audio, tagged with its position in the recording.
public struct LiveAudioChunk: Equatable, Sendable {
  public let samples: [Float]
  public let startFrame: Int64
  /// Loudness of each capture source over exactly this span. Carried with the
  /// audio rather than in a second queue, so there is one ordering and one
  /// lock, and the speaker attributor cannot drift out of step with the text.
  public let micRMS: Float
  public let systemRMS: Float

  public init(samples: [Float], startFrame: Int64, micRMS: Float = 0, systemRMS: Float = 0) {
    self.samples = samples
    self.startFrame = startFrame
    self.micRMS = micRMS
    self.systemRMS = systemRMS
  }
}

/// A bounded hand-off from the audio thread to the transcription task.
///
/// `offer` is called from the mixer's serial queue, so it does the least
/// possible work: take the lock, append, return. It never overwrites and
/// never drops. Dropping audio would break the promise that the engine sees
/// exactly what the file receives, which is what keeps live timestamps and
/// file timestamps equal. So a full queue is a hard error: `offer` returns
/// `false`, `isOverflowed` latches, and the caller stops the live tier
/// instead of carrying on with times it can no longer trust.
public final class LiveAudioQueue: @unchecked Sendable {
  public let capacity: Int

  private var items: [LiveAudioChunk] = []
  private var overflowed = false
  private let lock: UnsafeMutablePointer<os_unfair_lock> = {
    let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    p.initialize(to: os_unfair_lock())
    return p
  }()

  public init(capacity: Int) {
    self.capacity = max(1, capacity)
    items.reserveCapacity(self.capacity)
  }

  deinit {
    lock.deinitialize(count: 1)
    lock.deallocate()
  }

  public var count: Int {
    os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
    return items.count
  }

  public var isOverflowed: Bool {
    os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
    return overflowed
  }

  /// Returns `false` when the queue is full. The stored items are untouched.
  @discardableResult
  public func offer(_ chunk: LiveAudioChunk) -> Bool {
    os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
    guard items.count < capacity else {
      overflowed = true
      return false
    }
    items.append(chunk)
    return true
  }

  /// Takes everything, in offer order, and frees the space again.
  public func drain() -> [LiveAudioChunk] {
    os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
    let out = items
    items.removeAll(keepingCapacity: true)
    return out
  }
}
