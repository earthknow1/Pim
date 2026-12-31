import TypingAssistantCore

/// The writer that answers a Layout or Undo shortcut. Each one keeps the record of its own edit and
/// checks the field itself, so that only the order is decided here.
@MainActor enum CorrectionRoute {
  case line
  case voice(Task<Void, Never>)
  case command(Task<Void, Never>)

  /// The offer on the screen comes first, then the last dictation. The commands answer the rest.
  @discardableResult static func send(
    _ action: ShortcutAction, settings: Settings? = nil, bundle: String?,
    line: SuggestionSession?, voice: VoiceSession, session: CommandSession
  ) -> Self {
    if line?.handle(action) == true { return .line }
    guard action == .undo, voice.canUndo else {
      voice.invalidateUndo()
      return .command(session.handle(action, settings: settings))
    }
    return .voice(
      Task {
        let undone = await voice.undo()
        session.finishVoiceUndo(undone, canRetry: voice.canUndo, bundle: bundle)
      })
  }
}

/// What the writers hear when the person moves on, and in which order. Each one keeps a mark of its
/// own, because they ask different questions: the line follows every letter, a command that waits
/// ends at every key, and a dictation follows the time of the edit in its audio.
@MainActor enum MovedOn {
  static func typed(
    _ text: String, layout: KeyboardLayout, mode: String,
    line: SuggestionSession?, voice: VoiceSession?, session: CommandSession
  ) {
    voice?.invalidateUndo()
    // Two writers would correct the same word.
    let mode = line?.ownsAuto == true ? "Manual" : mode
    FocusedElement.withInputBudget {
      session.typed(text, layout: layout, mode: mode, asynchronous: true)
    }
  }

  /// A key that types nothing, a click, scrolling, or text that Pim cannot follow.
  static func elsewhere(voice: VoiceSession?, session: CommandSession) {
    voice?.invalidateUndo()
    session.contextChanged()
  }
}
