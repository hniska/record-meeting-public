import Foundation

/// What `claude auth status --json` reports. A logged-out CLI is a normal
/// answer, not an error, so Settings can offer a Sign in button.
public struct ClaudeAuthStatus: Sendable, Equatable, Decodable {
  public let loggedIn: Bool
  public let authMethod: String?
  public let email: String?
  public let subscriptionType: String?

  public init(loggedIn: Bool, authMethod: String? = nil, email: String? = nil,
              subscriptionType: String? = nil) {
    self.loggedIn = loggedIn
    self.authMethod = authMethod
    self.email = email
    self.subscriptionType = subscriptionType
  }
}

/// Runs the locally installed `claude` CLI in print mode to turn a transcript
/// into meeting notes. It uses whatever account the CLI is already logged in
/// with, so the user needs no API key here and pays nothing beyond their
/// subscription.
///
/// The invocation is deliberately hermetic: no tools, no MCP servers, no
/// skills, and no settings files. The notes must depend only on the prompt the
/// user can see and edit in Settings, never on a CLAUDE.md that happens to sit
/// in some directory.
public final class ClaudeCodeClient {
  private let executable: URL
  private let model: String
  private let runner: CommandRunner

  public init(executable: URL, model: String = "sonnet", runner: CommandRunner = ProcessCommandRunner()) {
    self.executable = executable
    self.model = model
    self.runner = runner
  }

  /// Where the CLI usually lives. `override` is the Settings field; when it is
  /// set but wrong we return nil rather than quietly using a different binary,
  /// so the user sees their own mistake.
  public static func locateExecutable(override: String?) -> URL? {
    let fm = FileManager.default
    if let override {
      let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        return fm.isExecutableFile(atPath: url.path) || fm.fileExists(atPath: url.path) ? url : nil
      }
    }
    let home = fm.homeDirectoryForCurrentUser
    let candidates = [
      home.appendingPathComponent(".local/bin/claude"),
      URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
      URL(fileURLWithPath: "/usr/local/bin/claude"),
      home.appendingPathComponent(".claude/local/claude"),
    ]
    return candidates.first { fm.fileExists(atPath: $0.path) }
  }

  /// Arguments for one print-mode turn. Pure, so the hermetic flags are
  /// pinned by a test rather than by review. `jsonSchema`, when given, asks
  /// the CLI to constrain its output to that schema; omitting it (the
  /// default) leaves the argument list byte-identical to before this option
  /// existed.
  public static func printArguments(
    model: String, systemPrompt: String, jsonSchema: String? = nil
  ) -> [String] {
    var args = [
      "-p",
      "--output-format", "json",
      "--model", model,
      "--system-prompt", systemPrompt,
      // Nothing to run, nothing to ask about, nothing to load.
      "--tools", "",
      "--permission-prompts", "none",
      "--setting-sources", "",
      "--strict-mcp-config",
      "--disable-slash-commands",
      "--no-session-persistence",
    ]
    if let jsonSchema {
      args.append(contentsOf: ["--json-schema", jsonSchema])
    }
    return args
  }

  public static let authArguments = ["auth", "status", "--json"]

  /// The environment to hand the CLI.
  ///
  /// Inheriting ours is not enough. A GUI app launched from Finder gets a
  /// small environment from launchd, and without both `CLAUDE_CONFIG_DIR` and
  /// `USER` the CLI cannot find its stored credentials: it reports
  /// "Not logged in · Please run /login" and exits 1, while the very same CLI
  /// works in a terminal. Measured, not guessed - neither variable alone is
  /// enough, both together are.
  ///
  /// Only missing keys are filled in, so a user who points the CLI at another
  /// config directory keeps their choice.
  public static func childEnvironment(
    inheriting parent: [String: String], home: String
  ) -> [String: String] {
    var env = parent
    if env["HOME"]?.isEmpty != false { env["HOME"] = home }
    if env["USER"]?.isEmpty != false {
      let name = NSUserName()
      env["USER"] = name.isEmpty ? (home as NSString).lastPathComponent : name
    }
    if env["PATH"]?.isEmpty != false { env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" }
    if env["CLAUDE_CONFIG_DIR"]?.isEmpty != false {
      env["CLAUDE_CONFIG_DIR"] = (env["HOME"] ?? home) + "/.claude"
    }
    return env
  }

  private static var currentChildEnvironment: [String: String] {
    childEnvironment(
      inheriting: ProcessInfo.processInfo.environment,
      home: FileManager.default.homeDirectoryForCurrentUser.path)
  }

  public func authStatus() async throws -> ClaudeAuthStatus {
    let result = try await runner.run(
      executable: executable, arguments: Self.authArguments,
      environment: Self.currentChildEnvironment, stdin: "", timeout: 30)
    guard let data = result.stdout.data(using: .utf8),
      let status = try? JSONDecoder().decode(ClaudeAuthStatus.self, from: data)
    else {
      throw Self.error(
        code: -1,
        "Could not read the Claude Code login status. \(Self.detail(result))")
    }
    return status
  }

  /// One turn: `prompt` on stdin, the model's text back. Throws on a CLI
  /// error, a non-zero exit, output that is not the JSON we asked for, or an
  /// empty `result`.
  public func complete(
    systemPrompt: String, prompt: String, timeout: TimeInterval = 300
  ) async throws -> String {
    let envelope = try await runPrintMode(
      arguments: Self.printArguments(model: model, systemPrompt: systemPrompt),
      prompt: prompt, timeout: timeout)
    let text = envelope["result"] as? String ?? ""
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      let message = "Claude Code returned an empty result."
      Log.error(.summary, message)
      throw Self.error(code: -4, message)
    }
    return text
  }

  /// One turn constrained by a JSON schema (`--json-schema`). Shares the same
  /// run and error handling as `complete`, but the CLI's envelope also
  /// carries an undocumented `structured_output` field alongside `result`.
  /// When it is present (a non-null object), it is the schema-constrained
  /// output itself and is preferred; `result` may wrap the same content in
  /// prose or code fences. Whether the CLI actually populates this field with
  /// `--output-format json` is not documented anywhere - it was verified by
  /// the opt-in live test - so the fallback to `result` (which a later
  /// decoder strips fences from) covers the case where it is absent.
  ///
  /// Unlike `complete`, an empty `result` alone is not an error here: the
  /// schema-constrained answer commonly lands entirely in `structured_output`
  /// while `result` stays empty. Only when neither carries anything does this
  /// throw.
  public func completeStructured(
    systemPrompt: String, prompt: String, schema: String, timeout: TimeInterval = 90
  ) async throws -> String {
    let envelope = try await runPrintMode(
      arguments: Self.printArguments(model: model, systemPrompt: systemPrompt, jsonSchema: schema),
      prompt: prompt, timeout: timeout)

    if let structured = envelope["structured_output"], !(structured is NSNull),
      let data = try? JSONSerialization.data(withJSONObject: structured)
    {
      return String(decoding: data, as: UTF8.self)
    }

    let text = envelope["result"] as? String ?? ""
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      let message = "Claude Code returned an empty result."
      Log.error(.summary, message)
      throw Self.error(code: -4, message)
    }
    return text
  }

  /// Shared body of `complete` and `completeStructured`: runs the CLI with
  /// the given arguments and `prompt` on stdin, and applies the error
  /// handling both rely on before either looks at `result` - a non-zero
  /// exit, output that is not the JSON envelope we asked for, or `is_error`
  /// all throw here. Whether an empty `result` is itself an error differs
  /// between the two callers (`completeStructured` can still succeed off
  /// `structured_output` alone), so that check is left to each of them.
  /// Returns the decoded envelope as a dictionary so a caller can also read
  /// fields `PrintResult` does not model, such as `structured_output`.
  private func runPrintMode(
    arguments: [String], prompt: String, timeout: TimeInterval
  ) async throws -> [String: Any] {
    let result = try await runner.run(
      executable: executable,
      arguments: arguments,
      environment: Self.currentChildEnvironment,
      stdin: prompt,
      timeout: timeout)

    guard result.status == 0 else {
      // The CLI prints its JSON envelope even when it fails, and the useful
      // part is `result` - "Not logged in · Please run /login" and the like.
      // Prefer it over the raw text, whose first 300 characters are counters.
      let message = Self.decode(result.stdout)?.result.map {
        "Claude Code failed: \($0)"
      } ?? "Claude Code exited with status \(result.status). \(Self.detail(result))"
      Log.error(.summary, message)
      throw Self.error(code: Int(result.status), message)
    }

    guard let data = result.stdout.data(using: .utf8),
      let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      let message = "Claude Code returned output that could not be read. \(Self.detail(result))"
      Log.error(.summary, message)
      throw Self.error(code: -1, message)
    }

    if envelope["is_error"] as? Bool == true {
      let text = envelope["result"] as? String ?? ""
      let message = text.isEmpty ? "Claude Code reported an error." : text
      Log.error(.summary, "Claude Code failed: \(message)")
      throw Self.error(code: -2, message)
    }

    return envelope
  }

  // MARK: - Private

  private struct PrintResult: Decodable {
    let result: String?
    let isError: Bool?

    enum CodingKeys: String, CodingKey {
      case result
      case isError = "is_error"
    }
  }

  private static func decode(_ stdout: String) -> PrintResult? {
    guard let data = stdout.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(PrintResult.self, from: data)
  }

  /// The most useful few hundred characters of what the CLI actually said.
  private static func detail(_ result: CommandResult) -> String {
    let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let body = stderr.isEmpty ? stdout : stderr
    return body.isEmpty ? "It printed nothing." : String(body.prefix(300))
  }

  private static func error(code: Int, _ message: String) -> NSError {
    NSError(domain: "ClaudeCode", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }
}
