import Foundation
import RecordMeetingCore

/// TextRefiner stub for driving cleanup logic in tests without a model. Set
/// `handler` to map an invocation to a canned answer, or have it throw to
/// simulate a refusal/timeout. Every call is recorded so a test can assert on
/// what was actually sent.
final class StubTextRefiner: TextRefiner, @unchecked Sendable {
  struct Invocation {
    let lines: [String]
    let language: String?
    let template: String
  }

  var handler: ((Invocation) throws -> [String])?
  private(set) var invocations: [Invocation] = []

  func refine(lines: [String], language: String?, template: String) async throws -> [String] {
    let invocation = Invocation(lines: lines, language: language, template: template)
    invocations.append(invocation)
    guard let handler else { return lines }
    return try handler(invocation)
  }
}
