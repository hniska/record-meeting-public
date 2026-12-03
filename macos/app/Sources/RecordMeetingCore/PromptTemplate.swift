import Foundation

/// The "copy with prompt" feature prepends an instruction prompt to a raw
/// transcript so the result can be pasted straight into ChatGPT/Claude. The
/// template is user-editable; `render` substitutes the transcript into it.
public enum PromptTemplate {
  /// Placeholder replaced by the transcript body when rendering.
  public static let placeholder = "{{TRANSCRIPT}}"

  /// Shipped default prompt. The transcript goes near the end, followed only
  /// by a short language reminder: on a long transcript, a rule read before
  /// it lost to the English skeleton.

  /// Passed to `claude -p` with every notes call. It exists only to stop a
  /// chatty wrapper around the answer; all real instruction lives in the
  /// user-editable template, so this stays short and is not a setting.
  public static let systemPrompt =
    "You write meeting notes. Follow the user's instructions exactly. "
    + "Unless they say otherwise, write in the main language of the transcript. "
    + "Return only the requested notes, with no preamble and no closing remark."

  /// Placeholder replaced by the running summary so far, in the rolling
  /// notes prompt.
  public static let summaryPlaceholder = "{{SUMMARY}}"

  /// Placeholder replaced by the transcript text added since the last
  /// rolling-notes tick.
  public static let newTextPlaceholder = "{{NEW}}"

  /// Placeholder replaced by the cards captured so far, in the live-cards
  /// prompt.
  public static let cardsPlaceholder = "{{CARDS}}"

  /// Placeholder replaced by the name of the spoken language, in the live
  /// cleanup prompt.
  public static let languagePlaceholder = "{{LANGUAGE}}"

  /// Placeholder replaced by the numbered lines to correct, in the live
  /// cleanup prompt. Named distinctly from `newTextPlaceholder` because
  /// cleanup sends whole lines to rewrite, not new text to fold into a
  /// summary.
  public static let textPlaceholder = "{{TEXT}}"

  /// Passed to `claude -p` with every live-cards call. A separate system
  /// prompt from `systemPrompt` above: this one asks for JSON, and "You
  /// write meeting notes" would fight it.
  public static let cardsSystemPrompt =
    "You extract meeting items as JSON. Follow the user's instructions exactly. "
    + "Return only the JSON object requested, with no preamble, no fences and no closing remark."

  /// Passed as the on-device model's session instructions with every
  /// live-cleanup call (a fresh `LanguageModelSession` per batch - see
  /// CLAUDE.md). A rewriting task, not a notes task, so this stays separate
  /// from `systemPrompt`: "You write meeting notes" would fight it.
  public static let cleanupSystemPrompt =
    "You correct dictated meeting speech. Follow the user's instructions exactly. "
    + "Return only the corrected lines requested, with no preamble and no closing remark."

  /// Shared by the two long prompts, so the Markdown skeleton exists once.
  private static let notesIntro = """
    You are an expert meeting-note editor.

    I will provide a raw transcript from a meeting, presentation, workshop, interview, or panel discussion. The transcript may contain speaker labels such as [SPEAKER_A], [SPEAKER_B], timestamps, transcription errors, repeated words, unfinished sentences, mixed languages, and unclear names.

    Your task is to create clear, polished meeting notes from the transcript.
    """

  private static let notesBody = """
    Speaker identification rules:

    * Map speaker labels to real names only when the transcript supports it.
    * If a role is clear but the name is not, use the role.
    * If neither name nor role is clear, keep the original speaker label.
    * Never invent names.
    * Mark uncertain mappings as "uncertain".

    Language: write the meeting notes in the main language of the transcript, including the headings, the table headers, and the fixed phrases in this prompt (such as "Not specified"). Translate them. This prompt is in English only for convenience; write in English only when the transcript is mainly in English.

    Use this structure:

    # Meeting notes

    ## Context

    Briefly describe what the meeting or session was about.

    ## Participants and speakers

    List the identified speakers and roles if available.

    ## Executive summary

    Write 5-8 bullet points with the most important takeaways.

    ## Main topics discussed

    Group the discussion into logical sections. For each section:

    * Summarize the key points.
    * Include important decisions, dates, dependencies, and open questions.
    * Attribute important statements to the correct speaker where useful.

    ## Decisions

    List clear decisions only. If no explicit decision was made, write:
    "No explicit decisions were captured in the transcript."

    ## Action items

    Create a table with:

    * Action item
    * Owner
    * Deadline or timing
    * Source/context

    If the owner or deadline is unclear, write "Not specified".

    ## Open questions

    List unresolved questions, parked questions, or topics that were deferred.

    ## Important dates and milestones

    List all concrete dates, deadlines, or planned milestones mentioned in the transcript.

    ## Risks, dependencies, and uncertainties

    List any risks, dependencies, unclear points, or areas where the transcript suggests further clarification is needed.

    ## Cleaned-up terminology

    List important terms, acronyms, products, organizations, and names that appeared in the transcript. Correct obvious transcription mistakes, but do not guess if uncertain.

    Rules:

    * Do not fabricate facts.
    * Do not add external knowledge.
    * Preserve uncertainty where the transcript is unclear.
    * Remove filler, repetition, mic checks, and irrelevant logistics unless they matter.
    * Keep the notes concise but complete.
    * If the transcript contains Q&A, separate audience questions from presenter answers.
    * If something sounds like a transcription error, write the most likely interpretation and mark it as uncertain.

    Transcript:

    \(placeholder)

    Reminder: write the notes in the main language of the transcript, including the headings.
    """

  /// The `Copy for AI` step: a human is on the other end and can answer.
  private static let copySpeakerStep = """
    Before writing the final notes, check whether the speaker labels can be mapped to real names.

    If speaker names can be confidently inferred from the transcript, use those names in the notes.

    If some speaker names are uncertain, start by showing a proposed speaker map and ask me to confirm or correct it before creating the final notes.

    If the transcript already clearly identifies the speakers, continue directly to the meeting notes.
    """

  /// The `Summarize` step: `claude -p` is one turn with nobody to ask.
  private static let notesSpeakerStep = """
    Before writing the final notes, check whether the speaker labels can be mapped to real names.

    If speaker names can be confidently inferred from the transcript, use those names in the notes.

    If some speaker names are uncertain, keep the original speaker label and mark the mapping as "uncertain". Write the notes in one pass: do not ask a question, because nobody can answer it.

    If the transcript already clearly identifies the speakers, continue directly to the meeting notes.

    Return only the meeting notes as Markdown, with no preamble and no closing remark.
    """

  /// Default for the Summarize / auto-summarize path.
  public static let defaultNotesTemplate =
    notesIntro + "\n\n" + notesSpeakerStep + "\n\n" + notesBody

  /// Default for the rolling notes shown in the recording panel.
  public static let defaultRollingTemplate = """
    You are keeping running notes during a live meeting.

    You get the notes so far and only the newest part of a rough, real-time draft transcript. The draft has transcription errors, unfinished sentences, and speaker labels such as [YOU] and [OTHERS].

    Return the updated running notes: a short flat list of at most 8 Markdown bullets, newest information folded in.

    Rules:

    * Keep what still matters from the notes so far; drop what the new text has answered or replaced.
    * Write in the same language as the transcript.
    * Mark anything that sounds like a decision with "Decision:" and anything owed by someone with "Action:".
    * Do not fabricate. If the new text adds nothing, return the notes so far unchanged.
    * No heading, no preamble, no closing remark. Bullets only.

    Notes so far:

    {{SUMMARY}}

    New transcript text:

    {{NEW}}
    """

  public static let defaultTemplate =
    notesIntro + "\n\n" + copySpeakerStep + "\n\n" + notesBody

  /// Default for the live-cards extraction ticked during recording. Asks for
  /// bare JSON only; the calibration rules are what keep the feed from
  /// filling up with restated small talk.
  public static let defaultCardsTemplate = """
    You are extracting structured items from a live meeting.

    You get the cards captured so far, one per line as "id | KIND | text", and only the newest part of a rough, real-time draft transcript. The draft has transcription errors, unfinished sentences, and speaker labels such as [YOU] and [OTHERS].

    Return a JSON object of the shape {"items": [...]}. Each item has:

    * kind: one of decision, action, risk, blocker, question.
    * text: one sentence, in the same language as the transcript.
    * evidence: a VERBATIM span copied from the new text, never paraphrased, at least five words.
    * owner (optional): who is responsible.
    * due (optional): when it is due.
    * supersedes (optional): the id of a card above that this item replaces or restates.

    Calibration:

    * An action with no owner and no deadline is not an action: emit it as a question.
    * A requirement or decision stated conditionally ('we would probably need…') is a question, not a decision.
    * A blocker is something that has already stopped work; a risk has not stopped anything yet.
    * Do not fabricate. Do not repeat an item already in the cards list unless the new text changes it; then set supersedes.
    * If nothing new qualifies, return {"items":[]}.

    Cards so far:

    {{CARDS}}

    New transcript text:

    {{NEW}}
    """

  /// Default for the live-cleanup rewrite ticked during recording. The exact
  /// wording the probes validated (see the plan): an English prompt with the
  /// language named in it outperformed a translated one, and naming what not
  /// to touch (names, numbers, technical terms) is the whole job of the
  /// prompt - the guard is what actually enforces it.
  public static let defaultCleanupTemplate = """
    Correct the {{LANGUAGE}} dictation. Keep the meaning exactly. Remove filler words and false starts. Correct punctuation and capitals. Do not change names, numbers or technical terms. Return one corrected line for each input line, in the same order.

    {{TEXT}}
    """

  /// Combine a prompt template with a transcript. If the template contains the
  /// `{{TRANSCRIPT}}` placeholder, the transcript replaces every occurrence;
  /// otherwise the transcript is appended after a blank line so a template that
  /// dropped the placeholder still produces usable output.
  public static func render(template: String, transcript: String) -> String {
    render(template: template, values: [placeholder: transcript])
  }

  /// Combine a prompt template with one or more named values. Every
  /// placeholder present in the template is replaced everywhere it appears.
  /// If the template contains none of them the values are appended after a
  /// blank line, so a template the user emptied or edited past recognition
  /// still produces something the model can act on.
  public static func render(template: String, values: [String: String]) -> String {
    var rendered = template
    var substituted = false
    for placeholder in values.keys.sorted() {
      guard rendered.contains(placeholder) else { continue }
      rendered = rendered.replacingOccurrences(of: placeholder, with: values[placeholder] ?? "")
      substituted = true
    }
    if substituted { return rendered }

    let appended = values.keys.sorted()
      .compactMap { values[$0] }
      .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .joined(separator: "\n\n")
    let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return appended }
    return appended.isEmpty ? trimmed : trimmed + "\n\n" + appended
  }
}
