import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestTime
import FabricUI
import FabricWork
import Testing

/// The composer controller (ES 1.8.6 rules 8 to 11, C54): in-memory submission and restore on failure, slash
/// commands, drafts and composing signals.
@MainActor
@Suite
struct ComposerControllerTests {
    /// The composer empties the moment Return is pressed, while the inbox write is still running; when the inbox
    /// reports a full disk, the exact document comes back (formatting included) with the disk-full notice.
    @Test func composerKeepsTextWhenInboxReportsDiskFull() async {
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(failing: .diskFull, sendGate: gate, openSends: false)
        fixture.type("hello **there**")
        let written = fixture.controller.textView.document

        fixture.pressReturn()
        await gate.untilWaiting(1)
        let whileRecording = fixture.controller.textView.string
        gate.open()
        await fixture.controller.sendsSettled()

        #expect(written == RichDocument(blocks: [.paragraph([.text("hello "), .styled(.bold, [.text("there")])])]))
        #expect(whileRecording.isEmpty)
        #expect(fixture.controller.textView.document == written)
        #expect(fixture.controller.notice == .sendFailed(.diskFull))
        #expect(fixture.sender.sent.count == 1)
    }

    /// A recorded send leaves the composer empty, clears the notice of an earlier failure and deletes the draft.
    @Test func recordedSendClearsTheComposerAndDeletesTheDraft() async {
        let fixture = ComposerControllerFixture()
        fixture.type("ship it")

        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(fixture.controller.textView.string.isEmpty)
        #expect(fixture.controller.notice == nil)
        #expect(fixture.sender.sent.map { $0.content["body"] } == ["ship it"])
        #expect(fixture.drafts.deletes == [ComposerFixture.draftKey])
    }

    /// Return with attachment chips and no text hands the chips to the host to send as files and empties the chips, so
    /// a pasted file is sent and never sent twice.
    @Test func returnHandsTheAttachmentChipsToTheHostOnce() async {
        let fixture = ComposerControllerFixture()
        let file = URL(filePath: "/Users/someone/Pictures/beach.jpg")
        fixture.controller.composer(fixture.controller.textView, didPasteAttachments: [.file(file)], changeCount: 3)

        fixture.pressReturn()
        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(fixture.host.sentAttachments == [[.file(file)]])
        #expect(fixture.controller.attachments.isEmpty)
        #expect(fixture.sender.sent.isEmpty)
    }

    @Test func recordingFilesKeepsTheRowButDoesNotOwnTheNextDraft() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        var finish: (@MainActor () -> Void)?
        fixture.host.whenRecording = { finish = $0.recordingFiles([.generate()]) }
        let file = URL(filePath: "/fixture/archive.txt")
        let composer = fixture.controller
        composer.composer(composer.textView, didPasteAttachments: [.file(file)], changeCount: 1)
        let height = surface.accessoryHeight(cardHeight: 700)
        fixture.pressReturn()
        let done = try #require(finish)
        #expect(composer.attachments.isEmpty && !surface.sendability.sends)
        #expect(surface.chips.first?.remove.isEnabled == false && surface.accessoryHeight(cardHeight: 700) == height)
        fixture.pressReturn()
        fixture.type("Next message")
        composer.composer(composer.textView, didPasteAttachments: [.file(file)], changeCount: 2)
        done()
        #expect(fixture.host.sentAttachments == [[.file(file)]])
        #expect(surface.chips.first?.remove.isEnabled == true && composer.attachments == [.file(file)])
        #expect(composer.textView.string == "Next message")
    }

    @Test func aRefusedCaptionRestoresTheEditableAttachmentInPlace() async {
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(failing: .diskFull, sendGate: gate, openSends: false)
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.type("Summer proofs")
        let file = URL(filePath: "/fixture/July.txt")
        fixture.controller.composer(fixture.controller.textView, didPasteAttachments: [.file(file)], changeCount: 1)
        let height = surface.accessoryHeight(cardHeight: 700)
        fixture.pressReturn()
        await gate.untilWaiting(1)
        let pending = surface.accessoryHeight(cardHeight: 700)
        let removable = surface.chips.first?.remove.isEnabled
        gate.open()
        await fixture.controller.sendsSettled()

        #expect(height == pending && removable == false)
        #expect(fixture.controller.textView.string == "Summer proofs" && fixture.controller.attachments == [.file(file)])
        #expect(surface.chips.first?.remove.isEnabled == true && fixture.host.sentAttachments.isEmpty)
    }

    /// A one-word edit targets the correct occurrence inside an imported structure, even when the same
    /// words occur elsewhere. Its spoiler remains concealed in the fallback sent to other clients.
    @Test(arguments: ["spoiler", "table", "quote", "details"])
    func changingImportedTextRetainsItsSourceMarkup(_ target: String) async throws {
        let fixture = ComposerControllerFixture()
        let source = "<p>public old; <span data-mx-spoiler=\"reason\">spoiler old</span></p>"
            + "<table><thead><tr><th>label</th></tr></thead><tbody><tr><td>table old</td></tr></tbody></table>"
            + "<blockquote><ol><li>quote old</li></ol></blockquote>"
            + "<details><summary>summary</summary><p>details old</p></details>"
        let original = RichContent.document(html: source)
        let loaded = EditableMessage(event: try EventId("$own"), document: original, mentions: MentionExtractor.mentions(in: original))
        fixture.controller.beginEdit(of: loaded)
        let field = fixture.controller.textView
        let range = (field.string as NSString).range(of: target + " old")
        try #require(range.location != NSNotFound)

        field.insertText("new", replacementRange: NSRange(location: NSMaxRange(range) - 3, length: 3))
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let sent = try #require(fixture.sender.sent.first)
        guard case .object(let revision) = sent.content["m.new_content"],
            case .string(let html) = revision["formatted_body"], case .string(let fallback) = revision["body"] else {
            Issue.record("Expected a formatted replacement")
            return
        }

        #expect(RichContent.document(html: html) == RichContent.document(html: source.replacingOccurrences(of: target + " old", with: target + " new")))
        #expect(!fallback.contains("spoiler old") && !fallback.contains("spoiler new"))
        #expect(fallback.contains("[Spoiler for reason]"))
    }

    /// When a requested format change would reveal the concealed parts of an imported paragraph,
    /// Save leaves the editor open with the requested change and never submits a degraded replacement.
    @Test func conflictingImportedFormatChangeKeepsTheDraft() async throws {
        let fixture = ComposerControllerFixture()
        let original = RichContent.document(html: "<p>public <span data-mx-spoiler>private</span></p>")
        let loaded = EditableMessage(event: try EventId("$own"), document: original, mentions: MentionExtractor.mentions(in: original))
        fixture.controller.beginEdit(of: loaded)
        let desired = RichDocument(blocks: [.paragraph([.styled(.bold, [.text("public private")])])])
        fixture.controller.textView.setDocument(desired)

        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(fixture.sender.sent.isEmpty)
        #expect(fixture.controller.textView.document == desired)
        #expect(fixture.controller.notice == .editFormattingUnavailable)
    }

    /// A normal word correction preserves the wire type of an action or notice. A literal command
    /// someone already sent remains part of the message.
    @Test(arguments: [TextMsgtype.emote, .notice, .text])
    func editingOneWordPreservesTheReceivedKindAndLiteralSlash(_ kind: TextMsgtype) async throws {
        let fixture = ComposerControllerFixture()
        let original = RichContent.document(html: "/plain keeps <strong>formatting</strong>")
        let edited = RichContent.document(html: "/plain retains <strong>formatting</strong>")
        fixture.controller.beginEdit(of: EditableMessage(event: try EventId("$own"), document: original,
            mentions: MentionExtractor.mentions(in: original), kind: kind))
        fixture.controller.textView.setDocument(edited)

        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let sent = try #require(fixture.sender.sent.first)
        guard case .object(let revision) = sent.content["m.new_content"] else {
            Issue.record("Expected a replacement")
            return
        }

        let wireType: String = switch kind { case .text: "m.text"; case .notice: "m.notice"; case .emote: "m.emote" }
        #expect(revision["msgtype"] == .string(wireType))
        #expect(revision["formatted_body"] == .string("/plain retains <strong>formatting</strong>"))
    }

    /// Editing a message that mentions Alice to also mention Bob sends an edit whose outer `m.mentions` is Bob alone:
    /// the mentions of the loaded message reach the edit, so Alice is not pinged again and Bob is.
    @Test func editOfLoadedMessagePingsOnlyTheUserItAdds() async throws {
        let fixture = ComposerControllerFixture()
        let event = try EventId("$own")
        let bob = try UserId("@bob:example.org")
        let alicePill = RichInline.mention(.user(ComposerFixture.alice), [.text("Alice")])
        let loaded = EditableMessage(
            event: event, document: RichDocument(blocks: [.paragraph([.text("hi "), alicePill])]),
            mentions: DocumentMentions(users: [ComposerFixture.alice], room: .absent))
        fixture.controller.beginEdit(of: loaded)
        fixture.controller.textView.setDocument(
            RichDocument(blocks: [.paragraph([.text("hi "), alicePill, .text(" and "), .mention(.user(bob), [.text("Bob")])])]))

        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let send = try #require(fixture.sender.sent.first)

        #expect(send.kind == .edit)
        #expect(send.target == .event(event))
        #expect(send.content["m.mentions"] == ["user_ids": ["@bob:example.org"]])
    }

    /// An unknown slash command is not sent until the user confirms; confirmed, it is sent as the literal text.
    @Test func unknownCommandIsSentAsTextOnlyAfterConfirmation() async {
        let fixture = ComposerControllerFixture()
        fixture.type("/frobnicate now")

        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(fixture.prompts.asked == ["unknown:frobnicate"])
        #expect(fixture.sender.sent.map { $0.content["body"] } == ["/frobnicate now"])
        #expect(fixture.controller.textView.string.isEmpty)
    }

    /// A command with an invalid argument keeps its text in the composer and says why; a valid room action goes to the
    /// host.
    @Test func invalidCommandIsRestoredAndRoomActionGoesToTheHost() async {
        let fixture = ComposerControllerFixture()
        fixture.type("/invite nobody")

        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let restored = fixture.controller.textView.string
        let notice = fixture.controller.notice
        fixture.controller.textView.setDocument(RichDocument(blocks: [.paragraph([.text("/leave")])]))
        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(restored == "/invite nobody")
        #expect(notice == .invalidCommand("invite"))
        #expect(fixture.host.actions == [.leave])
        #expect(fixture.sender.sent.isEmpty)
    }

    /// A room command handed to the host used up the text, so its draft is deleted and the command does not come back
    /// when the room opens again; a command with an invalid argument is back in the composer and keeps its draft.
    @Test func roomActionDeletesTheDraftAndAnInvalidCommandKeepsIt() async {
        let fixture = ComposerControllerFixture()
        fixture.type("/invite nobody")
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let deletesAfterInvalid = fixture.drafts.deletes
        fixture.controller.textView.setDocument(RichDocument(blocks: [.paragraph([.text("/topic Weekly sync")])]))

        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(deletesAfterInvalid.isEmpty)
        #expect(fixture.host.actions == [.topic(UserText("Weekly sync"))])
        #expect(fixture.drafts.deletes == [ComposerFixture.draftKey])
    }

    /// A burst of changes saves the draft once, after the last change, with the composer's document at that moment.
    @Test func burstOfChangesSavesTheDraftOnceAfterTheLast() async {
        let fixture = ComposerControllerFixture()
        fixture.type("draft")

        await fixture.passDraftDelay(afterWaiting: 5)
        await fixture.drafts.untilSaved(1)

        #expect(fixture.drafts.saves == [RichDocument(blocks: [.paragraph([.text("draft")])])])
    }

    @Test func undoSavesTheOriginalWordsEvenWhenTheCaretDoesNotMove() async throws {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.paste(.plain("Door A"), changeCount: 1)
        view.selectAll(nil)
        view.insertText("Door B", replacementRange: view.selectedRange())
        await fixture.passDraftDelay(afterWaiting: 2)
        await fixture.drafts.untilSaved(1)
        let caret = view.selectedRange()
        let undo = try #require(view.undoManager)
        undo.undo()
        try #require(view.string == "Door A" && view.selectedRange() == caret)
        await fixture.passDraftDelay(afterWaiting: 1)
        await fixture.drafts.untilSaved(2)
        #expect(fixture.drafts.saves == [
            RichDocument(blocks: [.paragraph([.text("Door B")])]),
            RichDocument(blocks: [.paragraph([.text("Door A")])]),
        ])
    }

    /// Text pasted with no keystroke after it is saved as the draft.
    @Test func pasteAloneSavesTheDraft() async {
        let fixture = ComposerControllerFixture()

        fixture.controller.textView.paste(.plain("pasted words"), changeCount: 1)
        await fixture.passDraftDelay(afterWaiting: 1)
        await fixture.drafts.untilSaved(1)

        #expect(fixture.drafts.saves == [RichDocument(blocks: [.paragraph([.text("pasted words")])])])
    }

    /// An accepted suggestion with no keystroke after it is saved as the draft, pill included, and the earlier
    /// keystrokes' saves give way to it.
    @Test func acceptedSuggestionAloneSavesTheDraft() async {
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice"]))
        fixture.type("@al")
        await fixture.controller.autocompleteSettled()

        fixture.pressReturn()
        await fixture.passDraftDelay(afterWaiting: 4)
        await fixture.drafts.untilSaved(1)

        #expect(fixture.drafts.saves == [RichDocument(blocks: [.paragraph([.mention(.user(ComposerFixture.alice), [.text("Alice")]), .text(" ")])])])
    }

    /// A failed send's text, put back into the composer, is saved as the draft although the send cancelled the save
    /// its typing had scheduled.
    @Test func failedSendSavesTheRestoredTextAsTheDraft() async {
        let fixture = ComposerControllerFixture(failing: .diskFull)
        fixture.type("hello")
        await fixture.time.clock(of: .continuous).sleepers(atLeast: 5)

        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        await fixture.passDraftDelay(afterWaiting: 6)
        await fixture.drafts.untilSaved(1)

        #expect(fixture.controller.notice == .sendFailed(.diskFull))
        #expect(fixture.drafts.saves == [RichDocument(blocks: [.paragraph([.text("hello")])])])
    }

    /// A saved draft fills an empty composer; a composer the user already typed into keeps its text.
    @Test func draftRestoresOnlyIntoAnEmptyComposer() async {
        let saved = RichDocument(blocks: [.paragraph([.styled(.italic, [.text("later")])])])
        let empty = ComposerControllerFixture(drafts: RecordingDrafts(initial: [ComposerFixture.draftKey: saved]))
        let typed = ComposerControllerFixture(drafts: RecordingDrafts(initial: [ComposerFixture.draftKey: saved]))
        typed.type("now")

        await empty.controller.restoreDraft()
        await typed.controller.restoreDraft()

        #expect(empty.controller.textView.document == saved)
        #expect(typed.controller.textView.string == "now")
    }

    /// A held conversation's text given back to a conversation with a saved draft (DESIGN 3.12.3): the draft comes in
    /// first and the text after it, and that is what is saved; given to a composer the person typed into, it goes after
    /// what they typed. Neither replaces the other.
    @Test func heldTextGoesAfterTheDraftOrTheTypedText() async {
        let saved = RichDocument(blocks: [.paragraph([.styled(.italic, [.text("later")])])])
        let held = RichContent.document(plainBody: "hello Bob")
        let drafted = ComposerControllerFixture(drafts: RecordingDrafts(initial: [ComposerFixture.draftKey: saved]))
        let typed = ComposerControllerFixture()
        typed.type("now")

        await drafted.controller.giveBack(held)
        await typed.controller.giveBack(held)
        await drafted.passDraftDelay(afterWaiting: 1)
        await drafted.drafts.untilSaved(1)

        let joined = RichDocument(blocks: [.paragraph([.styled(.italic, [.text("later")]), .lineBreak, .text("hello Bob")])])
        #expect(drafted.controller.textView.document == joined)
        #expect(drafted.drafts.saves == [joined])
        #expect(typed.controller.textView.string == "now\nhello Bob")
    }

    /// The saved draft's read is slow (held here); meanwhile the person types a message and sends it, which empties the
    /// composer again; then the read lands. The composer stays empty: the old draft does not come back after the send.
    @Test func aDraftReadLandingAfterASendPutsNothingBack() async {
        let saved = RichDocument(blocks: [.paragraph([.text("an old draft")])])
        let reads = ComposerGate()
        let fixture = ComposerControllerFixture(drafts: RecordingDrafts(initial: [ComposerFixture.draftKey: saved], readGate: reads))
        let restoring = Task { await fixture.controller.restoreDraft() }
        await reads.untilWaiting(1)
        fixture.type("sent now")
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let afterSend = fixture.controller.textView.string

        reads.open()
        await restoring.value

        #expect(afterSend.isEmpty)
        #expect(fixture.controller.textView.string.isEmpty, "the composer shows \(fixture.controller.textView.string)")
        #expect(fixture.sender.sent.count == 1)
    }

    /// A send that fails while an input method composes is put back only after the composition is committed, before
    /// the committed text.
    @Test func failedSendWaitsForTheCompositionToEnd() async {
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(failing: .diskFull, sendGate: gate, openSends: false)
        fixture.type("first")
        fixture.pressReturn()
        await gate.untilWaiting(1)
        fixture.controller.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        gate.open()
        await fixture.controller.sendsSettled()
        let whileComposing = fixture.controller.textView.string
        fixture.controller.textView.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))

        #expect(whileComposing == "に")
        #expect(fixture.controller.textView.string == "first\n日")
    }

    /// A wait for the sends to settle ends when its task is cancelled while a send is still being recorded, so a caller
    /// that stops waiting (a scene that came to rest first, a quit given up) is never held by a send whose outcome
    /// never comes; the send itself goes on and settles later (CR-W13-152).
    @Test func cancelledWaitForTheSendsEndsWhileASendIsStillBeingRecorded() async {
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(sendGate: gate, openSends: false)
        let controller = fixture.controller
        let waiters = Activity.tracked()
        fixture.type("held")
        fixture.pressReturn()
        await gate.untilWaiting(1)
        let waiting: @MainActor () async -> Void = { await controller.sendsSettled() }
        let waiter = waiters.root("test.sendsSettled", operation: waiting)
        await waiters.quiescent()
        let parked = waiters.snapshot?.parked

        waiter.cancel()
        await waiters.quiescent()
        let afterCancel = waiters.snapshot?.live
        gate.open()
        await waiter.value
        await controller.sendsSettled()

        #expect(parked == ["test.sendsSettled"])
        #expect(afterCancel == 0)
        #expect(fixture.sender.sent.map { $0.content["body"] } == ["held"])
    }
}

/// Composing signals (ES 1.8.6 rule 11).
@Suite
struct ComposingSignalsTests {
    /// The typing notifications of `sink`, in order.
    @MainActor
    static func typing(in sink: RecordingSignalSink) -> [ComposingSignal] {
        sink.delivered.map(\.signal).filter { $0 != .startedComposing }
    }

    /// Return pressed 1 s after the first keystroke sends the message and the stop right after the start, in the
    /// composer's room, although the start is less than 4 s old.
    @MainActor
    @Test func sendRightAfterTheFirstKeystrokeStopsTyping() async {
        let sink = RecordingSignalSink()
        let fixture = ComposerControllerFixture()
        fixture.controller.signalSink = sink
        fixture.type("h")
        await fixture.time.advance(by: .seconds(1))

        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        #expect(fixture.sender.sent.count == 1)
        #expect(Self.typing(in: sink) == [.typing(.typing), .typing(.stopped)])
        #expect(sink.delivered.allSatisfy { $0.room == ComposerFixture.room })
    }

    /// Clearing the composer 2 s after the first keystroke sends the stop right after the start.
    @MainActor
    @Test func clearRightAfterTheFirstKeystrokeStopsTyping() async {
        let sink = RecordingSignalSink()
        let fixture = ComposerControllerFixture()
        fixture.controller.signalSink = sink
        fixture.type("hi")
        await fixture.time.advance(by: .seconds(2))

        fixture.controller.textView.selectAll(nil)
        fixture.controller.textView.deleteBackward(nil)

        #expect(fixture.controller.textView.string.isEmpty)
        #expect(Self.typing(in: sink) == [.typing(.typing), .typing(.stopped)])
    }

    /// One key a second for 19 s announces typing at 0, 6, 12 and 18 s: each refresh comes before the 10 s server
    /// timeout of the start before it runs out.
    @MainActor
    @Test func continuousTypingInTheComposerIsRefreshedBeforeTheServerTimeout() async {
        let sink = RecordingSignalSink()
        let fixture = ComposerControllerFixture()
        fixture.controller.signalSink = sink

        for _ in 0..<19 {
            fixture.type("a")
            await fixture.time.advance(by: .seconds(1))
        }

        #expect(Self.typing(in: sink) == Array(repeating: .typing(.typing), count: 4))
    }

    /// The first keystroke announces typing and composing; a keystroke before the 6 s refresh announces nothing;
    /// after 30 s the composing hint repeats with a refresh; ending stops typing.
    @Test func signalsFollowTheirSpacing() {
        var signals = ComposingSignals()
        let start = ManualTimeSource().timeSource.continuousNow

        let first = signals.keystroke(at: start)
        let soon = signals.keystroke(at: start + .seconds(5))
        let later = signals.keystroke(at: start + .seconds(31))
        let ended = signals.ended(at: start + .seconds(40))

        #expect(first == [.typing(.typing), .startedComposing])
        #expect(soon.isEmpty)
        #expect(later == [.typing(.typing), .startedComposing])
        #expect(ended == [.typing(.stopped)])
    }
}
