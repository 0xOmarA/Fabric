package import AppKit
package import FabricRichText
internal import FabricCore

/// The composer's text view (ES 1.8.6): an `NSTextView` whose text storage is the message being written.
///
/// It keeps the platform text system in charge of input (input methods, dictation, spell check, autocorrect, text
/// replacement, Services, Writing Tools, undo; Law 18) and adds the composer's rules on top, each reached through
/// `NSTextInputClient`:
///
/// 1. While `hasMarkedText()` is true it interprets no command and mutates no text: shortcuts, pill conversion and
///    the controller's reactions are suspended, and Return only commits the composition (C103).
/// 2. Keys reach `doCommand(by:)` and are decided by `ComposerKeyRules`; no `keyDown` handler intercepts a key.
/// 3. After a committed insertion, in `didChangeText`, synchronously with the input event, Markdown shortcuts apply
///    as their own undo group, preserving the selection (ES 1.7.7), then the controller hears of the change.
/// 4. An edit the composer makes for the user (a paste, an accepted suggestion, a Format menu action, Return on a
///    fence) is one undo group whose sub-edits stay silent; when it is done the controller hears of it once, as
///    after a keystroke, so the draft save, autocomplete and composing signals follow it too.
/// 5. The keystroke path does no store access, crypto or network: it edits the storage and returns.
///
/// ```swift
/// let view = ComposerTextView(typography: .standard)
/// view.actions = controller
/// ```
package final class ComposerTextView: NSTextView {
    /// The controller.
    package weak var actions: (any ComposerTextViewActions)?
    /// The conversation card around the box, which takes drags of files dropped on it (`ComposerTextView+Drop`); the
    /// surface showing the box sets it.
    package weak var dropCard: ConversationDropView?
    /// Fonts and paragraph styles.
    package let typography: ComposerTypography
    /// Which Markdown shortcuts apply.
    package var shortcutSettings = ShortcutSettings.standard
    /// What Return does.
    package var returnSetting = ReturnKeySetting.returnSends
    /// The key event being interpreted, whose modifiers decide the Return chord.
    private var interpretedEvent: NSEvent?
    /// How deep the view is inside `insertText`, so `didChangeText` leaves insertions to `insertText`.
    private var insertionDepth = 0
    /// Who is editing the storage now: while the composer edits it, `didChangeText` reacts to nothing, because the
    /// composer's edit reports itself once when it is done.
    var editSource = ComposerEditSource.textSystem
    /// The TextKit 2 content storage behind the view, kept alive with it.
    private let contentStorage: NSTextContentStorage
    /// Counts of the keystroke path, so tests check rule 5 (one reaction per committed change, no layout beyond the
    /// caret's) with numbers instead of a stopwatch.
    package internal(set) var statistics = ComposerTypingStatistics()
    /// Hears the view gaining (`true`) or losing the keyboard focus (the formatting row dims without it).
    package var focusChanged: @MainActor (Bool) -> Void = { _ in }
    /// Hears every change of the storage, an input method's marked text included (the placeholder hides under it),
    /// which the controller only hears of once committed.
    package var contentChanged: @MainActor () -> Void = {}
    /// Where the custom emotes in the text read their images (the account's media repository); none draws each as a
    /// quiet square. Held weakly: AppKit can keep a text view after its composer, window and account session are gone
    /// (a quit window's field outlived them all, 2026-11-17), and the field must never keep the session's source, its
    /// repository and its reads alive with it; the session holds the source while it lives.
    package weak var emoteImages: (any InlineImageSource)?
    /// The image subscriptions of the emotes shown, by image.
    var emoteTokens: [MxcUri: MediaInterestToken] = [:]
    /// The image elements VoiceOver reads the emotes of the text by, one per emote kept for the field's life.
    var emoteElements: [EmoteValue: NSAccessibilityElement] = [:]

    /// A composer drawing with `typography`, on a TextKit 2 stack of its own.
    package init(typography: ComposerTypography) {
        self.typography = typography
        let container = NSTextContainer(size: NSSize(width: 400, height: Double.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        let layoutManager = NSTextLayoutManager()
        layoutManager.textContainer = container
        contentStorage = NSTextContentStorage()
        contentStorage.addTextLayoutManager(layoutManager)
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 60), textContainer: container)
        configureTextSystem()
    }

    /// Composers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Records the event whose commands follow, so a Return knows its chord, then lets the text system interpret it.
    override package func keyDown(with event: NSEvent) {
        interpretedEvent = event
        defer { interpretedEvent = nil }
        super.keyDown(with: event)
    }

    /// Decides a command with `ComposerKeyRules` and carries it out.
    override package func doCommand(by selector: Selector) {
        let modifiers = (interpretedEvent ?? NSApp.currentEvent)?.modifierFlags ?? []
        let action = ComposerKeyRules.action(for: ComposerKey(selector, modifiers: modifiers), in: keyContext())
        switch action {
        case .passToTextSystem: super.doCommand(by: selector)
        case .commitComposition: commitComposition()
        case .send: actions?.composerShouldSend(self)
        case .insertNewline: insertComposerNewline()
        case .openCodeBlock(let language): openCodeBlock(language)
        case .closeCodeBlock: closeCodeBlock()
        case .editLastMessage: actions?.composerShouldEditLastMessage(self)
        case .cancelReplyOrEdit: actions?.composerShouldCancelReplyOrEdit(self)
        case .returnFocus: actions?.composerShouldReturnFocus(self)
        case .moveFocus(let direction): actions?.composer(self, moveFocus: direction)
        case .popup(let command): actions?.composer(self, popupCommand: command)
        }
    }

    /// While a sheet or alert is up on the main window (DESIGN.md 3.29.2's "Under a sheet"), the composer under it
    /// answers no menu item: AppKit searches the main window's responder chain after the sheet's, so Format's items, Paste
    /// and the rest would otherwise act on a field the person cannot see behind the sheet.
    override package func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard !isUnderSheet else {
            return false
        }
        return super.validateUserInterfaceItem(item)
    }

    /// The menu items the composer answers, as `validateUserInterfaceItem(_:)` says, AppKit asking this first.
    override package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !isUnderSheet else {
            return false
        }
        return super.validateMenuItem(menuItem)
    }

    /// Whether the composer's window is the main window with a sheet up on it.
    private var isUnderSheet: Bool {
        ShellWindow.holding(self)?.isUnderSheet == true
    }

    /// The click that brings Fabric's window to the front also puts the caret where it lands (Slack's box does; the text
    /// system's default would only activate the window, leaving the focus where it was, so the first key typed would go
    /// to the timeline and only then reach the box).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Takes the keyboard focus and says so.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            focusChanged(true)
        }
        return became
    }

    /// Gives the keyboard focus up and says so.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusChanged(false)
        }
        return resigned
    }

    /// Inserts text, then, once the text system has finished with the insertion and when nothing is marked, reacts
    /// to it: shortcuts for the inserted text, then the controller. Reacting after `super` returns keeps the text
    /// system's own undo bookkeeping for the insertion in the typing's undo group, so a shortcut is exactly one Undo.
    override package func insertText(_ string: Any, replacementRange: NSRange) {
        insertionDepth += 1
        super.insertText(string, replacementRange: replacementRange)
        insertionDepth -= 1
        guard case .textSystem = editSource, insertionDepth == 0, !hasMarkedText() else {
            return
        }
        react(toInserted: (string as? NSAttributedString)?.string ?? (string as? String) ?? "")
    }

    /// Says the storage changed, an input method's marked text included; then reacts to a committed change that is
    /// not an insertion (a deletion, an autocorrection, a paste): nothing happens while text is marked or while the
    /// composer applies its own edit.
    override package func didChangeText() {
        super.didChangeText()
        contentChanged()
        guard case .textSystem = editSource, insertionDepth == 0, !hasMarkedText() else {
            return
        }
        react(toInserted: nil)
    }

    /// Tells the controller of a finished composer edit made for the user, as `didChangeText` does for the text
    /// system's changes. An edit nested in another composer edit, or in an insertion, leaves the report to the
    /// outer one, so the controller hears of each user action once; nothing is reported while text is marked.
    func reportComposerEdit() {
        guard case .textSystem = editSource, insertionDepth == 0, !hasMarkedText() else {
            return
        }
        react(toInserted: nil)
    }

    /// The reactions to a committed change: Markdown shortcuts for inserted text, then the controller.
    private func react(toInserted inserted: String?) {
        let interval = Signposts.begin(.uiKeystroke)
        defer { interval.end() }
        statistics.reactions &+= 1
        if let inserted {
            applyShortcuts(after: inserted)
        }
        actions?.composerDidCommitChange(self)
    }

    /// The state the key rules read.
    func keyContext() -> ComposerKeyContext {
        ComposerKeyContext(
            composition: hasMarkedText() ? .composing : .committed, content: string.isEmpty ? .empty : .hasText,
            popup: actions?.popupVisibility ?? .hidden, returnSetting: returnSetting, caretLine: caretLine(),
            reply: actions?.replyState ?? .none)
    }

    /// Return or Send while text is marked: the marked text becomes permanent and the input method forgets its
    /// composition; Return then sends nothing, and Send sends the committed text.
    package func commitComposition() {
        unmarkText()
        inputContext?.discardMarkedText()
    }

    /// Sets the text system's features (ES 1.8.6 rule 6): spell check, grammar, autocorrect, text replacement,
    /// dictation and Writing Tools on; smart quotes and dashes off, because they corrupt code; link detection off,
    /// because what is shown is what is sent.
    private func configureTextSystem() {
        isRichText = true
        importsGraphics = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        isContinuousSpellCheckingEnabled = true
        isGrammarCheckingEnabled = true
        isAutomaticSpellingCorrectionEnabled = true
        isAutomaticTextReplacementEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        writingToolsBehavior = .complete
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        typingAttributes = typography.plainAttributes
        setAccessibilityIdentifier("composer")
    }
}

/// Counts of a composer's keystroke path (ES 1.8.6 rule 5; ES-B5's gating half).
nonisolated package struct ComposerTypingStatistics: Sendable, Equatable {
    /// Reactions to committed changes: shortcuts, then the controller's autocomplete, signals and draft save.
    package var reactions = 0
    /// Layout passes the composer asked TextKit for: each caret geometry query lays out the caret's fragment (the popup
    /// is placed below it); the text system's own layout for drawing is not counted.
    package var layoutPasses = 0
}

/// Who is changing a composer's storage, which decides whether the change triggers the composer's reactions.
enum ComposerEditSource {
    /// The text system (typing, input methods, autocorrect, its own Format actions): each change is reacted to.
    case textSystem
    /// The composer's own edit: its sub-edits are not reacted to; the edit reports itself once when it is done.
    case composer
}
