package import AppKit
package import FabricComponents
package import FabricPresentation
package import FabricRichText
internal import FabricCore
internal import FabricPlatform
internal import FabricTextLayout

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
package final class ComposerTextView: ComposerNativeEditorView {
    /// The controller.
    package weak var actions: (any ComposerTextViewActions)?
    /// The conversation card around the box, which takes drags of files dropped on it (`ComposerTextView+Drop`); the
    /// surface showing the box sets it.
    package weak var dropCard: ConversationDropView?
    /// Fonts and paragraph styles.
    package private(set) var typography: ComposerTypography
    /// Which Markdown shortcuts apply.
    package var shortcutSettings = ShortcutSettings.standard
    /// What Return does.
    package var returnSetting = ReturnKeySetting.returnSends
    /// The key event being interpreted, whose modifiers decide the Return chord.
    private var interpretedEvent: NSEvent?
    private var startedWithMarkedText = false
    var pendingDraftPosition: DraftEditingPosition?
    /// The host resized this field during the current native key event.
    private var pendingKeyLayout = false
    /// Flush a wrap or unwrap after the text system finishes the key and before another event can see the old clip.
    func viewportHeightChanged() {
        if interpretedEvent != nil { pendingKeyLayout = true }
    }

    /// The keys, insertions, commands and pastes that came while a sent message's text waits in the box for its row
    /// (`holdKeys()`); nil when they edit at once.
    private var heldInput: [(ComposerTextView) -> Void]?

    /// Keeps the input from now until `typeHeldKeys()`, so nothing typed or pasted joins the text being sent.
    package func holdKeys() {
        if heldInput == nil { heldInput = [] }
    }

    /// Carries out the input held since `holdKeys()`, in order, on what the box holds now.
    package func typeHeldKeys() {
        guard let input = heldInput else { return }
        heldInput = nil
        // Up can open this box's inline editor while held keys are replaying. Follow that
        // focus change only. Switching rooms or windows cannot redirect the remaining keys.
        var target = self
        for key in input {
            let window = FormKit.window(of: self)
            let focused = window?.firstResponder === target
            key(target)
            if focused, let next = window?.firstResponder as? ComposerTextView, next !== target,
               let origin = actions as? ComposerController,
               next === self || (next.actions as? ComposerController)?.editOrigin === origin {
                target = next
            }
        }
    }

    /// Whether input came since `holdKeys()` and waits for `typeHeldKeys()`.
    package var holdsInput: Bool {
        heldInput?.isEmpty == false
    }

    /// Keeps `input` for `typeHeldKeys()` while input is held; false when it should run now.
    func holds(_ input: @escaping (ComposerTextView) -> Void) -> Bool {
        guard heldInput != nil else { return false }
        heldInput?.append(input)
        return true
    }

    /// How deep the view is inside `insertText`, so `didChangeText` leaves insertions to `insertText`.
    private var insertionDepth = 0
    var isInsertingText: Bool { insertionDepth > 0 }
    /// Whether the caret moved since the box last scrolled it into view (`caretMoved()`).
    var caretToReveal = false
    /// The document extent last supplied by the host. TextKit can refine its own height between host layouts.
    var fittedDocumentSize: CGSize?
    /// A resized viewport can rewrap the selected paragraph in AppKit's next native layout pass.
    var revealAfterRewrap = false

    /// Finish following the insertion point once the native text view has laid out its resized viewport.
    override package func layout() {
        super.layout()
        guard revealAfterRewrap else { return }
        revealAfterRewrap = false
        guard holdsFocus else { return }
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        caretToReveal = true
        revealCaretIfNeeded()
    }

    /// AppKit restores its pre-resize reading position here, after the host has finished sizing the field.
    /// Follow the editing selection after that restoration and the native paragraph layout it schedules.
    override package func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        guard holdsFocus else { return }
        revealAfterRewrap = true
        needsLayout = true
    }
    /// Whether the caret moved during the key command being carried out, which may scroll after it moves the caret.
    var caretMovedInCommand = false
    /// How many key commands are being carried out inside one another (a command can send another).
    private var commandDepth = 0
    /// Native commands can edit and move the selection several times before their final caret is known.
    var isPerformingCommand: Bool { commandDepth > 0 }
    /// Whether a character the person typed is being inserted: the text system scrolls to it itself, so the box reads no
    /// caret geometry for an ordinary keystroke.
    var typingOneCharacter = false
    /// Who is editing the storage now: while the composer edits it, `didChangeText` reacts to nothing, because the
    /// composer's edit reports itself once when it is done.
    var editSource = ComposerEditSource.textSystem
    /// Native Undo and Redo also edit storage without going through insertText.
    private var characterEdits: NotificationObservation?
    private var pendingUndo: NotificationObservation?
    private var pendingCharacterEdit: NSRange?
    /// The TextKit 2 content storage behind the view, kept alive with it.
    private let contentStorage: NSTextContentStorage
    /// Supplies the padded paragraph TextKit lays out for inline code.
    private let inlineCodeLayout: ComposerInlineCode

    /// Restyles the existing native storage without moving the caret, replacing attachments, or recording a draft edit.
    package func setTextSize(_ pointSize: Double) {
        guard typography.pointSize != pointSize else { return }
        typography = ComposerTypography(pointSize: pointSize, linkedRoomName: typography.linkedRoomName)
        inlineCodeLayout.typography = typography
        let format = InlineFormat(attributes: typingAttributes)
        if let storage {
            let runs = ComposerRuns.runs(of: storage)
            editingAsComposer {
                storage.beginEditing()
                for run in runs {
                    storage.addAttributes(typography.attributes(for: run.format, in: run.paragraph), range: run.range)
                }
                storage.endEditing()
            }
        }
        typingAttributes = typography.attributes(for: format, in: paragraph(at: selectedRange().location))
        caretToReveal = true
        needsDisplay = true
        contentChanged()
    }
    /// Counts of the keystroke path, so tests check rule 5 (one reaction per committed change, no layout beyond the
    /// caret's) with numbers instead of a stopwatch.
    package internal(set) var statistics = ComposerTypingStatistics()
    /// Hears the view gaining (`true`) or losing the keyboard focus (the formatting row dims without it).
    package var focusChanged: @MainActor (Bool) -> Void = { _ in }
    /// Pages the transcript that owns this field. Without a visible transcript, AppKit handles the command.
    package var scrollTranscriptPage: ((ReadingDirection) -> Bool)?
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
    /// The block of the empty last line, which holds no character to carry it: an empty box, or text ending in a line
    /// break (a list's next item after the new-line key, a code block's empty last line). Nil is a plain line.
    var trailingParagraph: ComposerParagraph?
    var pendingQuoteSpace: Int?
    /// The caret just after the space that accepting a suggestion supplied.
    var pendingCompletionSpace: Int?

    /// The last paragraph loses its attribute carrier when its last character is deleted.
    /// Transfer the block to the empty line. Clearing the whole message still resets the box.
    private func preserveEmptyBlockOnBackspace() -> Bool {
        let selection = selectedRange()
        let text = string as NSString
        guard !hasMarkedText(), selectedRanges.count == 1, NSMaxRange(selection) == text.length,
              !hasTrailingLine, let block = paragraph(at: selection.location), block.block != .divider else { return false }
        let line = paragraphRange(at: selection.location)
        guard line.location > 0, line == (selection.length > 0 ? selection : text.rangeOfComposedCharacterSequence(at: text.length - 1)) else { return false }
        asUserEdit {
            replace(line, with: ComposerNativeEditor.emptyText(), restoring: selection)
            setSelectedRange(NSRange(location: line.location, length: 0))
            setTrailingParagraph(block)
        }
        return true
    }
    /// The blocks' marks as last drawn, which tests and VoiceOver read.
    package internal(set) var drawnMarks: [ComposerDrawnMark] = []
    /// What VoiceOver last said of the caret's block, so it speaks again only when the block or the item changes.
    var spokenBlock: String?
    /// Where VoiceOver hears of the caret's block as it changes; tests record it.
    package var accessibilityPoster: any AccessibilityPosting = SystemAccessibilityPoster()
    /// Whether VoiceOver runs: the block is announced only then (DESIGN.md 3.32.6).
    package var screenReader: any ScreenReaderStatus = SystemScreenReaderStatus()
    /// Whether the view holds its window's keyboard focus, as `becomeFirstResponder` and `resignFirstResponder` said
    /// last: the format keys act only then.
    var holdsFocus = false

    /// The current keyboard assignments used by the text view.
    package var shortcutBindings: ShortcutBindings = .shared

    /// The system pasteboard for ordinary paste, or a private board in a keyboard test.
    package var pasteboardForReading: () -> NSPasteboard = { SuiteTextInput.pasteboard ?? .general }
    /// The marks' cache: computed again after a change of the text, its blocks or the view's width.
    var marksValid = false
    /// The width the cached marks were laid out at.
    var marksWidth: CGFloat = 0
    /// The room above a code block that opens the text and below the block that ends it, which TextKit's paragraph
    /// spacing leaves out at the text's ends.
    var blockEnds: (top: CGFloat, bottom: CGFloat) = (0, 0)
    /// The space the line before an empty last line carries for it, which is not that line's own.
    var emptyLineRoom: CGFloat = 0
    /// Hears every change of the formats at the caret or selection, a typing state included (⌘B with nothing selected),
    /// so the formatting bar's pressed cells follow them.
    package var formatsChanged: @MainActor () -> Void = {}
    /// The person's spelling choices, one for every composer of the app (Settings › Messages & Media, Edit › Spelling
    /// and Grammar), which this view follows; a view of its own until the surface binds the app's.
    package var spelling = ComposerSpellingPreference() {
        didSet { followSpelling() }
    }

    /// The text starts below the room a leading block keeps.
    override package var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x, y: origin.y + blockEnds.top)
    }

    /// The typing attributes; every change tells `formatsChanged`.
    override package var typingAttributes: [NSAttributedString.Key: Any] {
        didSet { formatsChanged() }
    }

    /// A composer drawing with `typography`, on a TextKit 2 stack of its own.
    package init(typography: ComposerTypography) {
        self.typography = typography
        inlineCodeLayout = ComposerInlineCode(typography: typography)
        let system = ComposerNativeEditor.textSystem()
        contentStorage = system.storage
        super.init(frame: system.frame, textContainer: system.container)
        contentStorage.delegate = inlineCodeLayout
        configureTextSystem()
        if let storage {
            characterEdits = NotificationObservation(
                center: .default, names: [NSTextStorage.willProcessEditingNotification], object: storage, delivery: .duringPost
            ) { [weak self] in
                guard let self, let storage = self.storage, storage.editedMask.contains(.editedCharacters) else { return }
                self.pendingCharacterEdit = storage.editedRange
                if let undo = self.undoManager, undo.isUndoing || undo.isRedoing, self.pendingUndo == nil {
                    self.pendingUndo = NotificationObservation(
                        center: .default, names: [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange], object: undo, delivery: .duringPost
                    ) { [weak self] in
                        guard let self else { return }
                        pendingUndo = nil
                        // Native undo can change the storage without asking the
                        // editor to refresh or save. Composer edits have already
                        // consumed the change in didChangeText.
                        if pendingCharacterEdit != nil { didChangeText() }
                    }
                }
            }
        }
        documentDecoration = { [weak self] in self?.composerDecoration() }
    }

    /// Composers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Records the event whose commands follow, so a Return knows its chord, then lets the text system interpret it.
    override package func keyDown(with event: NSEvent) {
        if holds({ $0.keyDown(with: event) }) {
            return
        }
        if !hasMarkedText(), ComposerShortcuts.unsupportedSnippetKey.matches(event) { return }
        interpretedEvent = event
        startedWithMarkedText = hasMarkedText()
        defer {
            startedWithMarkedText = false
            interpretedEvent = nil
            if pendingKeyLayout {
                pendingKeyLayout = false
                FormKit.window(of: self)?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        super.keyDown(with: event)
    }

    /// Decides a command with `ComposerKeyRules` and carries it out.
    override package func doCommand(by selector: Selector) {
        if holds({ $0.doCommand(by: selector) }) {
            return
        }
        if commandDepth == 0 {
            caretMovedInCommand = false
        }
        commandDepth += 1
        // A command can move the caret and then scroll on its own, or send another command that does: the caret's line
        // is shown again once the outermost command is done.
        defer {
            commandDepth -= 1
            if commandDepth == 0, caretMovedInCommand {
                caretToReveal = true
                revealCaretIfNeeded()
                // A capped host can finish sizing the document after the command scrolls. Check the empty
                // final line once more against that viewport before drawing it.
                if caretIsOnTrailingLine {
                    caretToReveal = true
                }
            }
        }
        guard isEditable else {
            super.doCommand(by: selector)
            return
        }
        let event = interpretedEvent ?? NSApp.currentEvent
        let key = ComposerKey(selector, modifiers: event?.modifierFlags ?? [])
        // An input method may commit during interpretation and still forward the same Return.
        if startedWithMarkedText, !hasMarkedText(), case .returnKey = key { return }
        if let event, !hasMarkedText(), let command = contextualShortcut(for: key), !shortcutBindings.keys(for: command).contains(where: { $0.matches(event) }) {
            if case .returnKey(.plain) = key, keyContext().popup == .hidden {
                performKeyAction(ComposerKeyRules.action(for: key, in: keyContext(returnSetting: .returnInsertsNewline)), fallback: selector)
            } else if case .returnKey(.command) = key {
                return
            } else {
                super.doCommand(by: selector)
            }
            return
        }
        performKeyAction(ComposerKeyRules.action(for: key, in: keyContext()), fallback: selector)
    }

    /// Runs a resolved composer action, or lets the text system interpret its own selector.
    func performKeyAction(_ action: ComposerKeyAction, fallback: Selector? = nil) {
        switch action {
        case .passToTextSystem:
            if fallback == #selector(NSResponder.deleteBackward(_:)), preserveEmptyBlockOnBackspace() { return }
            if let fallback { super.doCommand(by: fallback) }
        case .commitComposition: commitComposition()
        case .send: actions?.composerShouldSend(self)
        case .insertNewline: insertComposerNewline()
        case .leaveBlock: leaveBlock()
        case .leaveBlockAfter: leaveBlockAfter()
        case .leaveCodeBlock: leaveCodeBlock()
        case .removeBlock: removeBlock()
        case .indentItem: indentItems()
        case .outdentItem: outdentItems()
        case .ignore:
            if fallback == #selector(NSResponder.insertTab(_:)),
               !startedWithMarkedText, !hasMarkedText(), !isUnderSheet, let controller = actions as? ComposerController {
                if controller.pollDraft != nil {
                    controller.window?.layoutIfNeeded()
                    controller.composer(self, moveFocus: .forward)
                } else if string.isEmpty, trailingParagraph == nil {
                    (controller.observer as? ComposerSurfaceView)?.resumeDraftFromKeyboard()
                }
            }
        case .openCodeBlock(let language): openCodeBlock(language)
        case .closeCodeBlock: closeCodeBlock()
        case .editLastMessage: editLastSentMessage()
        case .cancelReplyOrEdit: actions?.composerShouldCancelReplyOrEdit(self)
        case .returnFocus: actions?.composerShouldReturnFocus(self)
        case .scrollTranscript(let direction):
            if isUnderSheet || scrollTranscriptPage?(direction) != true, let fallback {
                super.doCommand(by: fallback)
            }
        case .moveFocus(let direction): actions?.composer(self, moveFocus: direction)
        case .popup(let command): actions?.composer(self, popupCommand: command)
        }
    }

    /// Uses the existing last-message action with the current composer's scope.
    private func editLastSentMessage() {
        guard !hasMarkedText() else { return }
        actions?.composerShouldEditLastMessage(self)
    }

    /// While a sheet or alert is up on the main window (DESIGN.md 3.29.2's "Under a sheet"), the composer under it
    /// answers no menu item: AppKit searches the main window's responder chain after the sheet's, so Format's items, Paste
    /// and the rest would otherwise act on a field the person cannot see behind the sheet.
    override package func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard !isUnderSheet, !hasMarkedText() else {
            return false
        }
        return super.validateUserInterfaceItem(item)
    }

    /// The menu items the composer answers, as `validateUserInterfaceItem(_:)` says, AppKit asking this first.
    override package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !isUnderSheet, !hasMarkedText() else {
            return false
        }
        if let action = menuItem.action, let answer = validatePaste(action) {
            return answer
        }
        if let answer = validateBlockMenuItem(menuItem) {
            return answer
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
            holdsFocus = true
            focusChanged(true)
        }
        return became
    }

    /// Gives the keyboard focus up and says so.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            holdsFocus = false
            pendingCompletionSpace = nil
            actions?.composer(self, popupCommand: .dismiss)
            focusChanged(false)
        }
        return resigned
    }

    /// Editing inside a word temporarily shown as code keeps it intact when
    /// switching back. At either edge, new text must not extend a hidden link.
    private func keepEnclosingCodeFormat(at range: NSRange) {
        guard let storage, let saved = typingAttributes[.composerBeforeCode] as? ComposerBeforeCode else { return }
        let start = range.location
        let end = NSMaxRange(range)
        guard start > 0, end < storage.length,
              ComposerRuns.runs(of: storage, in: NSRange(location: start - 1, length: 1)).first?.beforeCode == saved.format,
              ComposerRuns.runs(of: storage, in: NSRange(location: end, length: 1)).first?.beforeCode == saved.format else {
            typingAttributes.removeValue(forKey: .composerBeforeCode)
            return
        }
    }

    /// Inserts text, then, once the text system has finished with the insertion and when nothing is marked, reacts
    /// to it: shortcuts for the inserted text, then the controller. Reacting after `super` returns keeps the text
    /// system's own undo bookkeeping for the insertion in the typing's undo group, so a shortcut is exactly one Undo.
    override package func insertText(_ string: Any, replacementRange: NSRange) {
        if holds({ $0.insertText(string, replacementRange: replacementRange) }) {
            return
        }
        let typed = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        if let location = pendingQuoteSpace {
            pendingQuoteSpace = nil
            if typed == " ", !hasMarkedText(), replacementRange.location == NSNotFound,
               selectedRange() == NSRange(location: location, length: 0), paragraph(at: location)?.keepsEmptyQuoteLine == true { return }
        }
        let selection = selectedRange()
        var replacement = replacementRange
        if let caret = pendingCompletionSpace {
            pendingCompletionSpace = nil
            if !hasMarkedText(), replacementRange.location == NSNotFound,
                selection == NSRange(location: caret, length: 0), let first = typed.first,
                (self.string as NSString).character(at: caret - 1) == 0x20 {
                if typed == " " { return }
                if ".,!?;…'’)]}،؛؟。，、！？：；）】".contains(first) {
                    replacement = NSRange(location: caret - 1, length: 1)
                }
            }
        }
        if selection.length > 0, selection.location == 0, selection.length == (self.string as NSString).length,
           !hasMarkedText(), replacementRange.location == NSNotFound || replacementRange == selection {
            let format = InlineFormat(styles: selectionFormatting.styles, link: nil)
            typingAttributes = typography.attributes(for: format, in: replacementParagraph)
        }
        if !hasMarkedText(), typingAttributes[.composerBeforeCode] != nil {
            let range = replacementRange.location == NSNotFound ? selection : replacementRange
            keepEnclosingCodeFormat(at: range)
        }
        let wasTyping = typingOneCharacter
        typingOneCharacter = typed.count == 1 && !typed.contains(where: \.isNewline)
        insertionDepth += 1
        super.insertText(string, replacementRange: replacement)
        insertionDepth -= 1
        typingOneCharacter = wasTyping
        guard case .textSystem = editSource, insertionDepth == 0, !hasMarkedText() else {
            return
        }
        react(toInserted: (string as? NSAttributedString)?.string ?? (string as? String) ?? "")
    }

    /// Expanding the edited range during an input event moves the insertion point to the end of
    /// the link. Let AppKit finish the edit and place the caret before updating the destination.
    private func finishAddressEdit() {
        guard let edit = pendingCharacterEdit, !hasMarkedText() else { return }
        pendingCharacterEdit = nil
        refreshTypedAddresses(after: edit)
    }

    /// Says the storage changed, an input method's marked text included; then reacts to a committed change that is
    /// not an insertion (a deletion, an autocorrection, a paste): nothing happens while text is marked or while the
    /// composer applies its own edit.
    override package func didChangeText() {
        pendingQuoteSpace = nil
        pendingCompletionSpace = nil
        finishAddressEdit()
        super.didChangeText()
        caretMoved()
        keepEmptyBoxPlain()
        blocksChanged()
        contentChanged()
        guard case .textSystem = editSource, insertionDepth == 0, !hasMarkedText() else {
            return
        }
        react(toInserted: nil)
    }

    /// An empty box is always one plain paragraph with no format on, whatever the deleted text was (the owner's report
    /// of 2026-11-18: a code block outlived Select All and Delete): when the text system's edit (a deletion, a cut, Select
    /// All and typing over it) leaves nothing, the empty line's block and the typing format go. The composer's own edits
    /// that leave an empty block on purpose (Return on a fence) are left alone; a text whose end is no longer an empty line
    /// has no empty last line to keep a block for.
    private func keepEmptyBoxPlain() {
        if !hasTrailingLine {
            trailingParagraph = nil
        }
        guard case .textSystem = editSource, !hasMarkedText(), (string as NSString).length == 0 else {
            return
        }
        trailingParagraph = nil
        typingAttributes = typography.plainAttributes
    }

    /// The selection moved: on the empty last line the typing attributes take that line's block (the text system would
    /// give them the line before it), and VoiceOver hears of a new block.
    override package func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if let caret = pendingCompletionSpace, selectedRange() != NSRange(location: caret, length: 0) {
            pendingCompletionSpace = nil
        }
        guard !stillSelecting, !hasMarkedText() else {
            return
        }
        caretMoved()
        syncTrailingTypingAttributes()
        speakCaretBlock()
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
            moveTextOffDivider()
            applyShortcuts(after: inserted)
        }
        actions?.composerDidCommitChange(self)
    }

    /// The state the key rules read, with an explicit Return behavior for a named action.
    func keyContext(returnSetting setting: ReturnKeySetting? = nil) -> ComposerKeyContext {
        ComposerKeyContext(
            composition: hasMarkedText() ? .composing : .committed, content: string.isEmpty ? .empty : .hasText,
            popup: actions?.popupVisibility ?? .hidden, returnSetting: setting ?? returnSetting, caretLine: caretLine(),
            reply: actions?.replyState ?? .none, place: caretPlace())
    }

    /// Return or Send while text is marked: the marked text becomes permanent and the input method forgets its
    /// composition; Return then sends nothing, and Send sends the committed text.
    package func commitComposition() {
        unmarkText()
        inputContext?.discardMarkedText()
    }

    /// Sets the text system's features (ES 1.8.6 rule 6): spell check, grammar, autocorrect and text replacement as the
    /// person's spelling choices say (`applySpelling`), dictation and Writing Tools on; smart quotes and dashes off,
    /// because they corrupt code; link detection off, because what is shown is what is sent.
    private func configureTextSystem() {
        ComposerNativeEditor.configure(self, typingAttributes: typography.plainAttributes, applySpelling: applySpelling)
        // Links read in Slack's link colour, underlined in it.
        let link = FabricColor.color(.link)
        linkTextAttributes = [.foregroundColor: link, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: link, .cursor: NSCursor.pointingHand]
        followSpelling()
    }

    /// Spelling marks stay off inline code and code blocks, which Slack never checks; prose keeps them.
    override package func setSpellingState(_ value: Int, range charRange: NSRange) {
        guard value != 0, let storage else {
            super.setSpellingState(value, range: charRange)
            return
        }
        for run in ComposerRuns.runs(of: storage, in: charRange) {
            let code: Bool = if case .codeBlock = run.paragraph?.block { true } else { run.format.styles.contains(.code) }
            super.setSpellingState(code ? 0 : value, range: run.range)
        }
    }

    /// Follows `spelling` from now on: its features at once, and every later change of its choices.
    func followSpelling() {
        spelling.observe(self) { [weak self] in self?.applySpelling() }
        applySpelling()
    }

    /// The text system's spelling features as the person's choices say: the red underline and grammar marks as Check
    /// Spelling While Typing and Check Grammar With Spelling say; automatic correction and text replacement, the two that
    /// change what was typed, both as Correct Spelling Automatically says.
    func applySpelling() {
        let choices = spelling.choices
        isContinuousSpellCheckingEnabled = choices.underlinesMisspellings
        isGrammarCheckingEnabled = choices.checksGrammar
        isAutomaticSpellingCorrectionEnabled = choices.correctsAutomatically
        isAutomaticTextReplacementEnabled = choices.correctsAutomatically
    }

    /// Gives the shared editor the current document marks and colour roles.
    private func composerDecoration() -> ComposerDocumentDecoration? {
        if !marksValid || marksWidth != bounds.width {
            _ = currentMarks()
        }
        guard !drawnMarks.isEmpty else { return nil }
        return ComposerDocumentDecoration(
            marks: drawnMarks,
            block: (FabricColor.color(.composerCodeFill), FabricColor.color(.composerCodeEdge)),
            inline: (
                FabricColor.color(.inlineCodeFill), FabricColor.color(.inlineCodeEdge),
                CGFloat(InlineCodeLayout.border), CGFloat(InlineCodeLayout.radius)),
            quote: FabricColor.color(.composerQuoteBar), marker: (typography.font(for: .plain, in: nil), FabricColor.color(.composerText)),
            rule: FabricColor.color(.hairline))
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
