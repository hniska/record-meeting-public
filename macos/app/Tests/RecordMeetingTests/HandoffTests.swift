import Foundation
import RecordMeetingCore

func runHandoffTests() {
  let shortPrompt = "Write the notes. See the attached file meeting_x.diarized.txt."
  let longPrompt = String(repeating: "x", count: ChatHandoff.linkLimit + 1)

  do {
    section("HandoffPlan: Claude app gets the prompt in a link, then the file")
    let plan = HandoffPlan.make(
      app: .claude, installedBundleIdentifier: "com.anthropic.claudefordesktop", prompt: shortPrompt)
    guard case .linkThenFile(let url) = plan.route else {
      check(false, "expected a link route"); return
    }
    check(url.absoluteString.hasPrefix("claude://claude.ai/new?q="), "the new-chat link")
    check(plan.clipboard == .nothing, "the clipboard is left alone")
    check(!plan.feedback.contains("sent"), "never claims the message was sent")
    check(plan.feedback.contains("attached"), "asks the user to check the attachment")
  }

  do {
    section("HandoffPlan: ChatGPT also gets the prompt on the clipboard")
    // The codex:// link is undocumented; if an update drops it, the message
    // box is empty and the clipboard is the way back.
    let plan = HandoffPlan.make(
      app: .chatGPT, installedBundleIdentifier: "com.openai.codex", prompt: shortPrompt)
    if case .linkThenFile = plan.route {} else { check(false, "expected a link route") }
    check(plan.clipboard == .prompt, "the prompt is also on the clipboard")
    check(plan.feedback.contains("⌘V") && plan.feedback.contains("clipboard"),
          "the feedback says the clipboard changed and how to paste")
  }

  do {
    section("HandoffPlan: no link means clipboard, then the file")
    let old = HandoffPlan.make(
      app: .chatGPT, installedBundleIdentifier: "com.openai.chat", prompt: shortPrompt)
    check(old.route == .clipboardThenFile, "the old ChatGPT build has no link")
    check(old.clipboard == .prompt, "so the prompt goes on the clipboard")
    let long = HandoffPlan.make(
      app: .claude, installedBundleIdentifier: "com.anthropic.claudefordesktop", prompt: longPrompt)
    check(long.route == .clipboardThenFile, "a prompt too long for a link is never cut to fit")
  }

  do {
    section("HandoffPlan: no app means the website and the full text on the clipboard")
    let claude = HandoffPlan.make(app: .claude, installedBundleIdentifier: nil, prompt: shortPrompt)
    check(claude.route == .webThenClipboard(URL(string: "https://claude.ai/new")!), "Claude on the web")
    check(claude.clipboard == .promptWithTranscript, "a website cannot get the file, so the text goes along")
    check(claude.feedback.contains("browser"), "the feedback says where it opened")
    let gpt = HandoffPlan.make(app: .chatGPT, installedBundleIdentifier: nil, prompt: shortPrompt)
    check(gpt.route == .webThenClipboard(URL(string: "https://chatgpt.com/")!), "ChatGPT on the web")
  }

  do {
    section("HandoffSource: the final transcript first, the live draft as a labelled fallback")
    let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("meeting_a.m4a")
    try! Data("x".utf8).write(to: audio)
    check(HandoffSource.best(for: audio) == nil, "audio alone has nothing to send")
    try! Data("[YOU] 00:00:01  hej".utf8).write(to: audio.liveTranscriptURL)
    let draft = HandoffSource.best(for: audio)
    check(draft?.url == audio.liveTranscriptURL && draft?.isDraft == true, "the draft, marked as a draft")
    try! Data("[SPEAKER_A] 00:00:01  Hej.".utf8).write(to: audio.diarizedTranscriptURL)
    let final = HandoffSource.best(for: audio)
    check(final?.url == audio.diarizedTranscriptURL && final?.isDraft == false,
          "the final transcript wins once it exists")
  }
}
