import Foundation
import RecordMeetingCore

#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - The refiner

#if canImport(FoundationModels)

/// Cleans live-draft lines with Apple's on-device model.
///
/// Lives in the App target, not Core (see CLAUDE.md): Core and the test
/// runner then never link a macOS-26-only framework, and only the app binary
/// needs the availability check. `LiveCleaner` and `SettingsWindow` never
/// name this type directly — only `CleanupRefinerFactory` below, which
/// compiles on any SDK.
@available(macOS 26.0, *)
struct FoundationModelRefiner: TextRefiner {
  private let model: SystemLanguageModel

  init(model: SystemLanguageModel) {
    self.model = model
  }

  /// A fresh `LanguageModelSession` per call: a reused session accumulates a
  /// transcript and would reach `.exceededContextWindowSize` partway through
  /// a long meeting. `sampling: .greedy` is deterministic — a guard-rejected
  /// line is final, never worth retrying with the same input. The line count
  /// is still checked by the caller (`CleanupBatch.apply`): guided generation
  /// still gets it wrong about 1 batch in 12.
  func refine(lines: [String], language: String?, template: String) async throws -> [String] {
    let prompt = CleanupPrompt.render(template: template, language: language, lines: lines)
    let session = LanguageModelSession(
      model: model, instructions: PromptTemplate.cleanupSystemPrompt)
    let words = lines.reduce(0) { $0 + $1.split(separator: " ").count }
    let response = try await session.respond(
      to: prompt, generating: CleanedLines.self,
      options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 4 * words + 32))
    return response.content.lines
  }
}

@available(macOS 26.0, *)
@Generable
private struct CleanedLines {
  @Guide(description: "One corrected line for each input line, same order, same count")
  var lines: [String]
}

#endif

// MARK: - Factory

/// Compiles on any SDK and returns `nil` / `.needsNewerOS` when the
/// framework is absent or the OS is older than macOS 26, so `LiveCleaner` and
/// `SettingsWindow` can name only this factory and never the
/// availability-gated `FoundationModelRefiner` type directly.
enum CleanupRefinerFactory {
  /// `nil` when the model cannot be used right now, for any reason. Callers
  /// are expected to have already checked `availability(language:)`, but
  /// this stays safe to call on its own.
  static func make() -> (any TextRefiner)? {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else { return nil }
    let model = SystemLanguageModel(
      useCase: .general, guardrails: .permissiveContentTransformations)
    guard case .available = model.availability else { return nil }
    return FoundationModelRefiner(model: model)
    #else
    return nil
    #endif
  }

  /// Re-read, never cached: called from Settings on appear, when the tier
  /// starts, and after any failure that might mean the model went away.
  /// `language` is an ISO code such as "sv", or nil to skip the
  /// per-language check (the Settings caption, shown before any recording
  /// has chosen a language).
  static func availability(language: String?) -> CleanupAvailability {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else { return .needsNewerOS }
    return currentAvailability(language: language)
    #else
    return .needsNewerOS
    #endif
  }

  /// Warms up the on-device model so the first real batch is not slowed by
  /// asset loading. Sessions are created fresh per batch (see
  /// `FoundationModelRefiner.refine`), but the assets this primes are shared
  /// underneath, so warming one throwaway session here still helps the first
  /// real one. Call from a detached task when the tier starts, never
  /// synchronously inside `LiveCleaner.start()` — that must return at once.
  /// A no-op below macOS 26 or without the framework.
  static func prewarm() {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else { return }
    let model = SystemLanguageModel(
      useCase: .general, guardrails: .permissiveContentTransformations)
    guard case .available = model.availability else { return }
    let session = LanguageModelSession(
      model: model, instructions: PromptTemplate.cleanupSystemPrompt)
    session.prewarm()
    #endif
  }

  #if canImport(FoundationModels)
  @available(macOS 26.0, *)
  private static func currentAvailability(language: String?) -> CleanupAvailability {
    let model = SystemLanguageModel(
      useCase: .general, guardrails: .permissiveContentTransformations)
    switch model.availability {
    case .available:
      break
    case .unavailable(let reason):
      switch reason {
      case .deviceNotEligible: return .deviceNotEligible
      case .appleIntelligenceNotEnabled: return .appleIntelligenceOff
      case .modelNotReady: return .modelNotReady
      @unknown default: return .modelNotReady
      }
    @unknown default:
      return .modelNotReady
    }
    guard let language else { return .ready }
    guard model.supportsLocale(Locale(identifier: localeIdentifier(for: language))) else {
      return .languageUnsupported(CleanupPrompt.languageName(for: language))
    }
    return .ready
  }

  /// ISO 639-1 code, as used elsewhere in the app (`AppState.sessionLanguage`),
  /// to a locale identifier `supportsLocale` can check against. Covers only
  /// the languages `CleanupPrompt.languageName` names; an unlisted code is
  /// passed through as-is, which `Locale` treats as a bare language subtag.
  private static func localeIdentifier(for code: String) -> String {
    switch code {
    case "sv": return "sv_SE"
    case "en": return "en_US"
    case "no": return "nb_NO"
    case "da": return "da_DK"
    case "fi": return "fi_FI"
    case "de": return "de_DE"
    default: return code
    }
  }
  #endif
}
