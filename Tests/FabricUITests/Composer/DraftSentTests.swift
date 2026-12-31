import AppKit
import FabricJSON
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing
@testable import FabricUI

/// A draft never comes back after its text was sent (ES 1.8.6 rule 8): the draft records the send it became before the
/// send is submitted, and a kill between the send's record and the draft's deletion leaves a draft the next composer
/// drops when the account recorded that send.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DraftSentTests {
    @Test(arguments: [false, true])
    func readingADirectMessageDoesNotRedateItsDraft(withFile: Bool) async throws {
        let clock = Mutex<Int64>(100)
        let store = try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey(), now: { clock.withLock { $0 } })
        let key = ComposerFixture.draftKey
        let old = RichDocument(blocks: [.paragraph([.text("Bring a chair.")])])
        let names = withFile ? ["Seating.pdf"] : []
        try await store.save(old, position: DraftEditingPosition.including(names), for: key)
        clock.withLock { $0 = 200 }
        let keeper = DraftKeeper(store: store, now: { clock.withLock { $0 } })
        let writer = Self.composer(drafts: keeper, sender: GatedSender(failing: nil, gate: Self.openGate()), sent: NoSentTransactions())
        await writer.restoreDraft()
        try #require(writer.setDraftAside(whenOpening: true))
        writer.keepDraftNow()
        let listed = try #require(try await keeper.drafts(of: key.account).first)
        #expect(listed.savedAt == 100)
        #expect(listed.document == old && listed.fileNames == names)
    }

    /// The original message belongs to a different thought, even after
    /// re-opening, changing one's mind about combining, or a rejected send.
    @Test func aSeparateReplyKeepsBothMessagesAcrossRelaunchAndUndo() async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let room = ComposerFixture.draftKey
        let old = RichDocument(blocks: [.paragraph([.text("Book a room.")])])
        let store = try await DraftStore.open(url, sealing: key)
        try await store.save(old, for: room)
        let rejects = GatedSender(failing: .diskFull, gate: Self.openGate())
        let first = Self.composer(drafts: store, sender: rejects, sent: NoSentTransactions())
        await first.restoreDraft()
        first.setDraftAside()
        first.textView.insertText("Meet at five.", replacementRange: first.textView.selectedRange())
        await first.saveDraft()
        let reopened = try await DraftStore.open(url, sealing: key)
        let writer = Self.composer(drafts: reopened, sender: rejects, sent: NoSentTransactions())
        await writer.restoreDraft()
        #expect(writer.textView.string == "Meet at five.")
        writer.joinEarlierMessage()
        #expect(writer.textView.string == "Book a room.\nMeet at five.")
        writer.textView.undoManager?.undo()
        #expect(writer.textView.string == "Meet at five.")
        #expect(writer.earlierMessage?.read()?.document == old)
        writer.textView.undoManager?.redo()
        #expect(writer.textView.string == "Book a room.\nMeet at five." && writer.earlierMessage == nil)
        writer.textView.undoManager?.undo()
        writer.send()
        await writer.sendsSettled()
        #expect(writer.textView.string == "Meet at five.")
        #expect(writer.earlierMessage?.read()?.document == old)
    }

    @Test func combiningAnInterruptedSentenceKeepsTheCurrentSelectionAndUndoesInOneStep() async throws {
        let store = try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey())
        let writer = Self.composer(drafts: store, sender: GatedSender(failing: nil, gate: Self.openGate()), sent: NoSentTransactions())
        await writer.restoreDraft()
        let editor = writer.textView
        let opening = "At noon we’ll "
        editor.insertText(opening, replacementRange: editor.selectedRange())
        writer.beginSeparateMessage()
        editor.insertText("need two people.", replacementRange: editor.selectedRange())
        let selection = NSRange(location: 5, length: 3)
        editor.setSelectedRange(selection)
        writer.joinEarlierMessage()
        let highlighted = NSRange(location: opening.utf16.count + selection.location, length: 3)
        #expect(editor.string == "At noon we’ll need two people." && editor.selectedRange() == highlighted)
        editor.undoManager?.undo()
        #expect(editor.string == "need two people." && editor.selectedRange() == selection && writer.earlierMessage != nil)
        editor.undoManager?.redo()
        #expect(editor.string == "At noon we’ll need two people." && editor.selectedRange() == highlighted)
    }

    @Test(arguments: [false, true])
    func anInterruptedQuickSendRecoversOnlyTheUnsentText(twoNotes: Bool) async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let room = ComposerFixture.draftKey
        let old = RichDocument(blocks: [.paragraph([.text("Initial proposal")])])
        let quick = RichDocument(blocks: [.paragraph([.text("Ready now")])])
        let oldest = twoNotes ? EarlierMessage(RichDocument(blocks: [.paragraph([.text("Ask Maya.")])]), position: nil) : nil
        let earlier = try #require(EarlierMessage(old, position: oldest?.appending(to: nil)))
        let transaction = TransactionId.generate()
        let store = try await DraftStore.open(url, sealing: key)
        try await store.markSending(quick, position: earlier.appending(to: nil), as: transaction, for: room)
        let reopened = try await DraftStore.open(url, sealing: key)
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: reopened, sender: sender, sent: RecordedSends([transaction]))
        await writer.restoreDraft()
        writer.send()
        await writer.sendsSettled()
        #expect(sender.sent.isEmpty)
        #expect(writer.textView.string.isEmpty)
        let remaining = try await reopened.draft(for: room)
        #expect(remaining.read == .saved(old))
        #expect(remaining.position?.earlier == oldest)
    }

    @Test func discardingTheLatestNoteKeepsTheEarlierOnesSeparate() async throws {
        let keeper = DraftKeeper(store: try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey()))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await writer.restoreDraft()
        for text in ["First", "Second", "Third"] {
            writer.beginSeparateMessage()
            writer.textView.insertText(text, replacementRange: writer.textView.selectedRange())
        }
        await writer.saveDraft()
        let current = try #require(try await keeper.drafts(of: ComposerFixture.draftKey.account).first)
        #expect(current.earlierCount == 2)
        let next = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await next.restoreDraft()
        next.beginSeparateMessage()
        try #require(next.earlierMessage?.count == 3)
        next.discardIfShowing(current)
        try await keeper.discard(current)
        next.joinEarlierMessage()
        #expect(next.textView.string == "Second")
        #expect(next.earlierMessage?.read()?.document == RichDocument(blocks: [.paragraph([.text("First")])]))
        #expect(sender.sent.isEmpty)
    }

    @Test(arguments: [false, true])
    func aSeparateAnswerNeverBorrowsTheEarlierFile(relaunch: Bool) async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let file = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "plan.pdf"))
        let original = try await DraftStore.open(url, sealing: key)
        let keeper = DraftKeeper(store: original)
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let first = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await first.restoreDraft()
        first.textView.insertText("Price estimate", replacementRange: first.textView.selectedRange())
        first.attach([file])
        first.setDraftAside()
        #expect(first.textView.string.isEmpty && first.attachments.isEmpty)
        first.textView.insertText("See you there.", replacementRange: first.textView.selectedRange())
        await first.saveDraft()
        let active = relaunch ? DraftKeeper(store: try await DraftStore.open(url, sealing: key)) : keeper
        let writer = Self.composer(drafts: active, sender: sender, sent: NoSentTransactions())
        await writer.restoreDraft()
        #expect(writer.textView.string == "See you there.")
        #expect(writer.attachments.isEmpty)
        #expect(writer.earlierHasExtras)
        writer.send()
        await writer.sendsSettled()
        #expect(sender.sent.count == 1)
        let restored = Self.composer(drafts: active, sender: sender, sent: NoSentTransactions())
        await restored.restoreDraft()
        #expect(restored.textView.string == "Price estimate")
        #expect(restored.attachments == [relaunch ? .missing("plan.pdf") : file])
    }

    @Test(arguments: [false, true])
    func aDraftCanWaitWhileAnsweringAnotherQuestion(missingFile: Bool) async throws {
        let store = try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey())
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let prior = Self.composer(drafts: DraftKeeper(store: store), sender: sender, sent: NoSentTransactions())
        await prior.restoreDraft()
        prior.textView.insertText("The budget can wait.", replacementRange: prior.textView.selectedRange())
        if missingFile { prior.attach([.missing("Route list.csv")]) }
        await prior.saveDraft()

        let keeper = DraftKeeper(store: store)
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        surface.frame = CGRect(x: 0, y: 0, width: 830, height: 200)
        surface.bind(writer)
        await writer.restoreDraft()
        ComposerSurfaceTests.lay(surface)
        #expect(!surface.setAsideButton.isHidden && surface.sendButton.isEnabled != missingFile)
        surface.setAsideButton.performClick(nil)
        ComposerSurfaceTests.lay(surface)
        #expect(writer.attachments.isEmpty && writer.textView.string.isEmpty)
        #expect(surface.setAsideButton.isHidden && surface.sendButton.isEnabled)
        surface.draftRetry.performClick(nil)
        ComposerSurfaceTests.lay(surface)
        #expect(!surface.setAsideButton.isHidden && surface.draftsButton.isEnabled)
        #expect(surface.sendButton.isEnabled != missingFile && surface.sendButton.isTinted != missingFile)
        surface.setAsideButton.performClick(nil)
        writer.textView.insertText("Go ahead with printing.", replacementRange: writer.textView.selectedRange())
        writer.send()
        await writer.sendsSettled()
        #expect(sender.sent.count == 1)
        let returned = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await returned.restoreDraft()
        #expect(returned.textView.string == "The budget can wait.")
        #expect(returned.attachments == (missingFile ? [.missing("Route list.csv")] : []))
    }

    @Test func aNewMessageDoesNotGainADraftShortcutOnTheFirstLetter() async throws {
        let store = try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey())
        let writer = Self.composer(drafts: store, sender: GatedSender(failing: nil, gate: Self.openGate()), sent: NoSentTransactions())
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        surface.frame = CGRect(x: 0, y: 0, width: 830, height: 200)
        surface.bind(writer)
        await writer.restoreDraft()
        writer.textView.insertText("Hello!", replacementRange: writer.textView.selectedRange())
        ComposerSurfaceTests.lay(surface)
        #expect(surface.setAsideButton.isHidden)
        #expect(surface.draftsButton.isEnabled)
    }

    @Test(arguments: [false, true])
    func returningToAnswerWithTwoUnfinishedMessagesDoesNotSendEither(withFile: Bool) async throws {
        let clock = Mutex<Int64>(100)
        let store = try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey(), now: { clock.withLock { $0 } })
        let keeper = DraftKeeper(store: store, now: { clock.withLock { $0 } })
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let first = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await first.restoreDraft()
        first.textView.insertText("I’m outside.", replacementRange: first.textView.selectedRange())
        try #require(first.setDraftAside())
        first.textView.insertText("The tickets are here.", replacementRange: first.textView.selectedRange())
        let file = ComposerAttachment.file(try Self.file().deletingLastPathComponent().appending(path: "Tickets.pdf"))
        if withFile { first.attach([file]) }
        first.textView.selectAll(nil)
        await first.saveDraft()
        clock.withLock { $0 = 200 }

        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        let window = ShellWindow(size: CGSize(width: 850, height: 600))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        writer.window = window
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        window.contentView = surface
        surface.bind(writer)
        await writer.restoreDraft()
        try #require(window.makeFirstResponder(writer.textView))
        ReturningComposer.waitForDraft(in: writer, answering: true)
        writer.keepDraftNow()
        let saved = try #require(try await keeper.drafts(of: ComposerFixture.draftKey.account).first)
        #expect(saved.savedAt == 100)
        #expect(writer.earlierMessage?.count == 2 && writer.textView.string.isEmpty && writer.attachments.isEmpty)
        writer.textView.insertText("Are we going?", replacementRange: writer.textView.selectedRange())
        writer.send()
        await writer.sendsSettled()
        #expect(sender.sent.map { $0.content["body"] } == ["Are we going?"])
        writer.joinEarlierMessage()
        #expect(writer.textView.string == "The tickets are here.")
        #expect(writer.attachments == (withFile ? [file] : []))
        #expect(writer.earlierMessage?.read()?.document == RichDocument(blocks: [.paragraph([.text("I’m outside.")])]))
    }

    @Test(arguments: [false, true])
    func undoRestoresTheReviewAlongWithTheDraft(removeFileFirst: Bool) async throws {
        let store = try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey())
        var position = try #require(DraftEditingPosition.including(["Board.txt"]))
        position.needsReview = true
        let document = RichDocument(blocks: [.paragraph([.text("Here is the board.")]), .paragraph([.text("Are you coming?")])])
        try await store.save(document, position: position, for: ComposerFixture.draftKey)
        let editor = Self.composer(drafts: DraftKeeper(store: store), sender: GatedSender(failing: nil, gate: Self.openGate()), sent: NoSentTransactions())
        await editor.restoreDraft()
        let view = editor.textView
        let undo = try #require(view.undoManager)
        let shown = view.document
        try #require(editor.needsDraftReview && editor.attachments == [.missing("Board.txt")])
        try #require(view.string == "Here is the board.\nAre you coming?")
        if removeFileFirst { editor.removeAttachment(at: 0) }
        view.selectAll(nil)
        view.deleteBackward(nil)
        if !removeFileFirst { editor.removeAttachment(at: 0) }
        #expect(!editor.needsDraftReview && view.string.isEmpty && editor.attachments.isEmpty)
        undo.undo()
        #expect(editor.needsDraftReview)
        undo.undo()
        #expect(editor.needsDraftReview)
        #expect(view.document == shown)
        #expect(editor.attachments == [.missing("Board.txt")])
        undo.redo()
        undo.redo()
        #expect(!editor.needsDraftReview && view.string.isEmpty && editor.attachments.isEmpty)
    }

    @Test func tabCanResumeWritingBeforeTheNoticeHasBeenLaidOut() async throws {
        let keeper = DraftKeeper(store: try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey()))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        surface.frame = CGRect(x: 0, y: 0, width: 830, height: 200)
        surface.bind(writer)
        await writer.restoreDraft()
        let view = writer.textView
        view.insertText("Meet at the door", replacementRange: view.selectedRange())
        view.setSelectedRange(NSRange(location: 12, length: 0))
        surface.layoutSubtreeIfNeeded()
        try #require(writer.setDraftAside(whenOpening: true))
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        view.insertText("side ", replacementRange: view.selectedRange())
        #expect(view.string == "Meet at the side door")
        #expect(sender.sent.isEmpty)
    }

    @Test func aFileAndAQuickAnswerCanTradePlacesWithoutMerging() async throws {
        let url = try Self.file()
        let file = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "Schedule.txt"))
        let keeper = DraftKeeper(store: try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey()))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        surface.frame = CGRect(x: 0, y: 0, width: 830, height: 240)
        surface.bind(writer)
        await writer.restoreDraft()
        let view = writer.textView
        view.insertText("Schedule", replacementRange: view.selectedRange())
        writer.attach([file])
        try #require(writer.setDraftAside())
        view.insertText("Thanks", replacementRange: view.selectedRange())
        ComposerSurfaceTests.lay(surface)
        #expect(surface.draftRetry.title == L10n.composerSwitchDrafts())
        let first = try #require(surface.draftMenu())
        #expect(!first.items.contains { $0.title == L10n.composerJoinEarlierDraft() })
        first.performActionForItem(at: try #require(first.items.firstIndex { $0.title.contains("Schedule.txt") }))
        ComposerSurfaceTests.lay(surface)
        #expect(surface.draftRetry.title == L10n.composerSwitchDrafts())
        #expect(view.string == "Schedule" && writer.attachments == [file])
        let second = try #require(surface.draftMenu())
        second.performActionForItem(at: try #require(second.items.firstIndex { $0.title == "Thanks" }))
        // An action from the previous menu cannot join the new selection.
        second.performActionForItem(at: try #require(second.items.firstIndex { $0.title == L10n.composerJoinEarlierDraft() }))
        #expect(view.string == "Thanks" && writer.attachments.isEmpty)
        #expect(sender.sent.isEmpty)
    }

    @Test func thePencilChoosesOneMessageAndSendsOnlyThatOne() async throws {
        let keeper = DraftKeeper(store: try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey()))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        surface.frame = CGRect(x: 0, y: 0, width: 830, height: 200)
        surface.bind(writer)
        await writer.restoreDraft()
        let view = writer.textView
        view.insertText("Where should we meet?", replacementRange: view.selectedRange())
        view.setSelectedRange(NSRange(location: 6, length: 6))
        try #require(writer.setDraftAside())
        view.insertText("Make the second show", replacementRange: view.selectedRange())
        let menu = try #require(surface.draftMenu())
        let row = try #require(menu.items.firstIndex { $0.title == "Where should we meet?" })
        menu.performActionForItem(at: row)
        #expect(view.string == "Where should we meet?" && view.selectedRange() == NSRange(location: 6, length: 6))
        #expect(view.undoManager?.canUndo != true)
        menu.performActionForItem(at: row)
        #expect(view.string == "Where should we meet?")
        writer.send()
        await writer.sendsSettled()
        #expect(sender.sent.map { $0.content["body"] } == ["Where should we meet?"])
        let next = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await next.restoreDraft()
        #expect(next.textView.string == "Make the second show" && next.earlierMessage == nil)
    }

    @Test func choosingAmongThreeDraftsKeepsTwoFilesWithTheSameNameSeparate() async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let keeper = DraftKeeper(store: try await DraftStore.open(url, sealing: key))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await writer.restoreDraft()
        let first = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "day/Tickets.pdf"))
        let last = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "night/Tickets.pdf"))
        let view = writer.textView
        view.insertText("Morning", replacementRange: view.selectedRange())
        writer.attach([first])
        try #require(writer.setDraftAside())
        view.insertText("What time?", replacementRange: view.selectedRange())
        writer.beginSeparateMessage()
        view.insertText("Evening", replacementRange: view.selectedRange())
        writer.attach([last])
        writer.chooseDraft(0, from: try #require(writer.earlierMessage))
        #expect(view.string == "What time?" && writer.attachments.isEmpty)
        writer.chooseDraft(1, from: try #require(writer.earlierMessage))
        #expect(view.string == "Morning" && writer.attachments == [first])
        writer.chooseDraft(1, from: try #require(writer.earlierMessage))
        #expect(view.string == "Evening" && writer.attachments == [last])
        await writer.saveDraft()
        let store = try await DraftStore.open(url, sealing: key)
        let next = Self.composer(drafts: DraftKeeper(store: store), sender: sender, sent: NoSentTransactions())
        await next.restoreDraft()
        #expect(next.textView.string == "Evening" && next.attachments == [.missing("Tickets.pdf")])
        next.chooseDraft(0, from: try #require(next.earlierMessage))
        #expect(next.textView.string == "Morning" && next.attachments == [.missing("Tickets.pdf")])
        next.send()
        #expect(sender.sent.isEmpty)
    }

    @Test func aPollAndAQuestionCanBeEditedIndependently() async throws {
        let keeper = DraftKeeper(store: try await DraftStore.open(Self.file(), sealing: DraftStoreTests.SwitchableKey()))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: false))
        let window = ShellWindow(size: CGSize(width: 830, height: 360))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = surface
        writer.window = window
        surface.bind(writer)
        await writer.restoreDraft()
        writer.beginPoll()
        writer.setPollChoice(0, "Today")
        writer.setPollChoice(1, "Tomorrow")
        ComposerSurfaceTests.lay(surface)
        let field = surface.pollRow.fields[1]
        try #require(window.makeFirstResponder(field))
        let selection = NSRange(location: 2, length: 4)
        (field.currentEditor() as? NSTextView)?.setSelectedRange(selection)
        let poll = try #require(writer.pollForDraft)
        try #require(writer.setDraftAside())
        window.makeFirstResponder(writer.textView)
        writer.textView.insertText("Are you in?", replacementRange: writer.textView.selectedRange())
        writer.chooseDraft(0, from: try #require(writer.earlierMessage))
        ComposerSurfaceTests.lay(surface)
        #expect(writer.pollForDraft == poll && writer.textView.string.isEmpty && !surface.draftsButton.isHidden)
        #expect(field.currentEditor() === window.firstResponder && (field.currentEditor() as? NSTextView)?.selectedRange() == selection)
        writer.chooseDraft(0, from: try #require(writer.earlierMessage))
        #expect(writer.pollDraft == nil && writer.textView.string == "Are you in?")
        #expect(writer.earlierMessage?.read()?.position?.poll == poll && sender.sent.isEmpty)
    }

    @Test func laterNotesCannotTakeAnEarlierFilesAccess() async throws {
        let url = try Self.file()
        let file = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "Tickets.pdf"))
        let keeper = DraftKeeper(store: try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey()))
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let writer = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await writer.restoreDraft()
        writer.textView.insertText("Tickets", replacementRange: writer.textView.selectedRange())
        writer.attach([file])
        try #require(writer.setDraftAside())
        writer.textView.insertText("Ask Sam", replacementRange: writer.textView.selectedRange())
        writer.beginSeparateMessage()
        writer.textView.insertText("Where are you?", replacementRange: writer.textView.selectedRange())
        writer.send()
        await writer.sendsSettled()
        #expect(sender.sent.map { $0.content["body"] } == ["Where are you?"])
        let next = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await next.restoreDraft()
        #expect(next.textView.string == "Ask Sam" && next.attachments.isEmpty)
        next.textView.selectAll(nil)
        next.textView.deleteBackward(nil)
        next.joinEarlierMessage()
        #expect(next.textView.string == "Tickets" && next.attachments == [file])
    }

    @Test func anEarlierFileStaysWithItsNoteWhenALaterReplyNeedsReview() async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let store = try await DraftStore.open(url, sealing: key)
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let first = Self.composer(drafts: DraftKeeper(store: store), sender: sender, sent: NoSentTransactions())
        await first.restoreDraft()
        first.textView.insertText("Proposed fees", replacementRange: first.textView.selectedRange())
        first.attach([.missing("Terms.pdf")])
        #expect(first.setDraftAside())
        try #require(first.earlierMessage?.read()?.position?.fileNames == ["Terms.pdf"])
        first.textView.insertText("I need to check first.", replacementRange: first.textView.selectedRange())
        first.attach([.missing("Estimate.pdf")])
        first.textView.selectAll(nil)
        first.beginSeparateMessage()
        first.textView.insertText("Meet us outside.", replacementRange: first.textView.selectedRange())
        first.send()
        await first.sendsSettled()
        #expect(sender.sent.isEmpty)
        #expect(first.textView.string == "I need to check first.\nMeet us outside.")
        #expect(first.attachments == [.missing("Estimate.pdf")])
        first.removeAttachment(at: 0)
        await first.saveDraft()

        let reopened = try await DraftStore.open(url, sealing: key)
        let next = Self.composer(drafts: reopened, sender: sender, sent: NoSentTransactions())
        await next.restoreDraft()
        next.send()
        #expect(next.needsDraftReview && sender.sent.isEmpty)
        next.approveDraft()
        #expect(!next.needsDraftReview && sender.sent.isEmpty)
        next.send()
        await next.sendsSettled()
        #expect(sender.sent.count == 1)
        let previous = try await reopened.draft(for: ComposerFixture.draftKey)
        #expect(previous.read == .saved(RichDocument(blocks: [.paragraph([.text("Proposed fees")])])))
        #expect(previous.position?.fileNames == ["Terms.pdf"])
    }

    @Test(arguments: [true, false])
    func returningDuringAQuickSendKeepsTheFileWithItsOwnMessage(recorded: Bool) async throws {
        let url = try Self.file()
        let store = try await DraftStore.open(url, sealing: DraftStoreTests.SwitchableKey())
        let keeper = DraftKeeper(store: store)
        let sender = GatedSender(failing: recorded ? nil : .diskFull, gate: Self.openGate())
        let first = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        await first.restoreDraft()
        let selection = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "plan.pdf"))
        first.attach([selection])
        #expect(first.setDraftAside())
        first.textView.insertText("Meet me outside", replacementRange: first.textView.selectedRange())
        first.send()
        first.keepDraftNow()

        let next = Self.composer(drafts: keeper, sender: sender, sent: NoSentTransactions())
        next.previousWriter = first
        await next.restoreDraft()
        #expect(next.textView.string == (recorded ? "" : "Meet me outside"))
        #expect(next.attachments == (recorded ? [selection] : []))
        #expect(next.earlierHasExtras == !recorded)
    }

    /// A fresh process has neither the original file permissions nor the pasted image.
    /// Return cannot send a caption until every missing attachment has a decision.
    @Test(arguments: ["", "Two proofs"])
    func reopeningADraftRequiresExplicitFileChoices(caption: String) async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let store = try await DraftStore.open(url, sealing: key)
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let original = Self.composer(drafts: DraftKeeper(store: store), sender: sender, sent: NoSentTransactions())
        await original.restoreDraft()
        if !caption.isEmpty { original.textView.insertText(caption, replacementRange: NSRange(location: 0, length: 0)) }
        let one = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "first/proof.pdf"))
        let two = ComposerAttachment.file(url.deletingLastPathComponent().appending(path: "second/proof.pdf"))
        original.attach([one, two, .image(Data([1, 2, 3]), typeIdentifier: "public.png")])
        await original.saveDraft()

        let reopened = try await DraftStore.open(url, sealing: key)
        let listing = try #require(try await reopened.drafts(of: ComposerFixture.account).first)
        let restored = Self.composer(drafts: DraftKeeper(store: reopened), sender: sender, sent: NoSentTransactions())
        await restored.restoreDraft()
        #expect(listing.fileNames == ["proof.pdf", "proof.pdf", L10n.composerPastedImage()])
        #expect(restored.attachments == listing.fileNames.map(ComposerAttachment.missing))
        #expect(restored.textView.string == caption)
        restored.send()
        restored.attach([one])
        restored.send()
        await restored.sendsSettled()
        #expect(sender.sent.isEmpty)
        #expect(restored.attachments == [one, .missing("proof.pdf"), .missing(L10n.composerPastedImage())])
        restored.removeAttachment(at: 2)
        restored.removeAttachment(at: 1)
        restored.removeAttachment(at: 0)
        await restored.saveDraft()
        #expect(try await reopened.drafts(of: ComposerFixture.account).flatMap(\.fileNames).isEmpty)
        if caption.isEmpty {
            #expect(try await reopened.draft(for: ComposerFixture.draftKey).read == DraftRead.none)
        } else {
            restored.send()
            await restored.sendsSettled()
            #expect(sender.sent.count == 1)
        }
    }

    /// The store reads a marked draft as `sending` until anything else writes it, and a deletion forgets the mark.
    @Test func markedDraftReadsAsSendingUntilItIsWrittenAgain() async throws {
        let store = try await DraftStore.open(try Self.file(), sealing: DraftStoreTests.SwitchableKey())
        let sent = RichDocument(blocks: [.paragraph([.text("ship it")])])
        let later = RichDocument(blocks: [.paragraph([.text("and then")])])
        let transaction = TransactionId.generate()

        try await store.markSending(sent, as: transaction, for: ComposerFixture.draftKey)
        let marked = try await store.draft(for: ComposerFixture.draftKey).read
        try await store.save(later, for: ComposerFixture.draftKey)
        let rewritten = try await store.draft(for: ComposerFixture.draftKey).read
        try await store.markSending(sent, as: transaction, for: ComposerFixture.draftKey)
        try await store.delete(ComposerFixture.draftKey)
        let deleted = try await store.draft(for: ComposerFixture.draftKey).read
        try await store.save(sent, for: ComposerFixture.draftKey)
        let savedAgain = try await store.draft(for: ComposerFixture.draftKey).read

        #expect(marked == .sending(sent, transaction))
        #expect(rewritten == .saved(later))
        #expect(deleted == DraftRead.none)
        #expect(savedAgain == .saved(sent))
    }

    /// The send's record reaches the inbox and the process dies before the draft's deletion commits (the store's own
    /// kill at `shared.uiState.beforeCommit`): the next composer of the room asks the account, which recorded the send,
    /// deletes the draft and stays empty, so Return cannot send the text again.
    @Test func killBeforeTheDraftsDeletionLeavesADraftTheNextComposerDrops() async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let text = RichDocument(blocks: [.paragraph([.text("ship it")])])
        let first = try await DraftStore.open(url, sealing: key)
        try await first.save(text, for: ComposerFixture.draftKey)
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let sending = Self.composer(drafts: first, sender: sender, sent: NoSentTransactions())
        await sending.restoreDraft()
        let kill = CrashScopeRule(name: "shared.uiState.beforeCommit", match: .occurrence(2), action: .halt)

        let scope = await CrashPoints.withRules([kill], world: url.deletingLastPathComponent()) { scope in
            sending.send()
            await sending.sendsSettled()
            return scope
        }
        let afterTheKill = try await DraftStore.open(url, sealing: key).draft(for: ComposerFixture.draftKey).read
        let recorded = RecordedSends(sender.sent.map(\.transaction))
        let reopened = Self.composer(drafts: try await DraftStore.open(url, sealing: key), sender: sender, sent: recorded)
        await reopened.restoreDraft()
        let left = try await DraftStore.open(url, sealing: key).draft(for: ComposerFixture.draftKey).read

        #expect(scope.life != .alive)
        #expect(sender.sent.count == 1)
        guard case .sending(text, let transaction) = afterTheKill else {
            Issue.record("the kill left \(afterTheKill), not the draft of the send")
            return
        }
        #expect(sender.sent.map(\.transaction) == [transaction])
        #expect(reopened.textView.string.isEmpty)
        #expect(left == DraftRead.none)
    }

    /// A draft whose send began but was never recorded (the inbox refused it, the process died before) comes back.
    @Test func draftOfASendNeverRecordedComesBack() async throws {
        let drafts = RecordingDrafts()
        let text = RichDocument(blocks: [.paragraph([.text("not yet")])])
        try await drafts.markSending(text, as: TransactionId.generate(), for: ComposerFixture.draftKey)
        let composer = Self.composer(drafts: drafts, sender: GatedSender(failing: nil, gate: Self.openGate()), sent: RecordedSends([]))

        await composer.restoreDraft()

        #expect(composer.textView.document == text)
        #expect(drafts.deletes.isEmpty)
    }

    /// A failed read keeps the local recovery action visible until the saved draft returns.
    @Test func unavailableDraftOffersRetryInTheComposer() async throws {
        let key = DraftStoreTests.SwitchableKey()
        let store = try await DraftStore.open(try Self.file(), sealing: key)
        let text = RichDocument(blocks: [.paragraph([.text("Keep this draft")])])
        try await store.save(text, for: ComposerFixture.draftKey)
        let composer = Self.composer(drafts: store, sender: GatedSender(failing: nil, gate: Self.openGate()), sent: NoSentTransactions())
        let surface = ComposerSurfaceView()
        surface.bind(composer)
        key.set(unlocked: false)

        await composer.restoreDraft()
        let failedRead = composer.notice
        let retry = (!surface.draftRetry.isHidden, surface.draftRetry.title)
        key.set(unlocked: true)
        surface.draftRetry.performClick(nil)
        _ = await composer.tasks.settled()

        #expect(failedRead == .draftReadUnavailable && retry.0 && retry.1 == L10n.designTryAgain())
        #expect(composer.notice == nil && surface.draftRetry.isHidden)
        #expect(composer.textView.document == text)
    }

    /// An unresolved previous send leaves its saved document protected until the inbox can answer.
    @Test func uncertainPreviousSendProtectsTheDraftUntilRetryResolvesIt() async throws {
        let drafts = RecordingDrafts()
        let text = RichDocument(blocks: [.paragraph([.text("Previous message")])])
        let transaction = TransactionId.generate()
        try await drafts.markSending(text, as: transaction, for: ComposerFixture.draftKey)
        let sender = GatedSender(failing: nil, gate: Self.openGate())
        let state = DraftSendResolution()
        let composer = Self.composer(drafts: drafts, sender: sender, sent: state)

        await composer.restoreDraft()
        let pending = (composer.notice, composer.textView.isEditable, composer.textView.string)
        composer.send()
        let kept = try await drafts.draft(for: ComposerFixture.draftKey).read
        await state.reportNotRecorded()
        composer.retryDraftRead()
        _ = await composer.tasks.settled()

        #expect(pending.0 == .draftSendUnresolved && !pending.1 && pending.2.isEmpty)
        #expect(kept == .sending(text, transaction) && sender.sent.isEmpty)
        #expect(composer.notice == nil && composer.textView.isEditable && composer.textView.document == text)
    }

    /// A version 1 file (the build before) opens in this build with its draft, which reads as saved and can be marked.
    @Test func versionOneFileKeepsItsDraftAndTakesTheMark() async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let text = RichDocument(blocks: [.paragraph([.text("from before")])])
        let old = try await SharedDatabase.open(url, kind: .uiState, modules: try SchemaModuleSet([DraftModuleVersionOne.self]), profile: .app, sealing: .perRowKeys)
        try await DraftStore(database: old.database, keys: DraftSealingKeys { _ in key }).saveAsVersionOne(text, for: ComposerFixture.draftKey)

        let store = try await DraftStore.open(url, sealing: key)
        let read = try await store.draft(for: ComposerFixture.draftKey).read
        let transaction = TransactionId.generate()
        try await store.markSending(text, as: transaction, for: ComposerFixture.draftKey)
        let marked = try await store.draft(for: ComposerFixture.draftKey).read

        #expect(read == .saved(text))
        #expect(marked == .sending(text, transaction))
    }

    /// A build of version 1 that saves over a marked draft (it never reads or writes the mark) leaves a draft this build
    /// reads as saved: the mark names the earlier bytes, not the new ones.
    @Test func olderBuildsSaveOverAMarkedDraftIsReadAsSaved() async throws {
        let url = try Self.file()
        let key = DraftStoreTests.SwitchableKey()
        let store = try await DraftStore.open(url, sealing: key)
        try await store.markSending(RichDocument(blocks: [.paragraph([.text("sent")])]), as: TransactionId.generate(), for: ComposerFixture.draftKey)
        let newer = RichDocument(blocks: [.paragraph([.text("typed in the older build")])])
        let old = try await SharedDatabase.open(url, kind: .uiState, modules: try SchemaModuleSet([DraftModuleVersionOne.self]), profile: .app, sealing: .perRowKeys)

        try await DraftStore(database: old.database, keys: DraftSealingKeys { _ in key }).saveAsVersionOne(newer, for: ComposerFixture.draftKey)
        let read = try await DraftStore.open(url, sealing: key).draft(for: ComposerFixture.draftKey).read

        #expect(read == .saved(newer))
    }

    /// A fresh `ui.sqlite` location.
    static func file() throws -> URL {
        try TestScratch.newFolder(named: "draft-sent").appending(path: "ui.sqlite")
    }

    static func openGate() -> ComposerGate {
        let gate = ComposerGate()
        gate.open()
        return gate
    }

    /// A composer of the fixture's room over `drafts`, sending through `sender`, asking `sent`.
    static func composer(drafts: any DraftStoring, sender: GatedSender, sent: any SentTransactionReading) -> ComposerController {
        let model = ComposerModel(
            room: ComposerFixture.room, own: ComposerModelFixtures.me, timeline: .main, sender: sender, fallback: RootThreadFallback(),
            capabilities: LiveCapabilities(.member))
        return ComposerController(
            configuration: ComposerConfiguration(
                model: model, draftKey: ComposerFixture.draftKey, drafts: drafts, suggestions: ListSuggestions(names: []), time: ManualTimeSource().timeSource,
                presentation: .offscreen(SurfaceRecorder()), sent: sent))
    }
}

/// A previous send whose record becomes readable after the user retries.
private actor DraftSendResolution: SentTransactionReading {
    /// The database initially cannot answer whether the send was recorded.
    private var state = SentTransactionState.unknown

    /// The latest answer from the inbox.
    func sentState(of transaction: TransactionId, in room: RoomId) async -> SentTransactionState { state }

    /// The inbox becomes readable and says the previous send was never recorded.
    func reportNotRecorded() { state = .notRecorded }
}

/// The account's recorded sends: these transactions.
struct RecordedSends: SentTransactionReading {
    let transactions: Set<TransactionId>

    /// Sends recorded under `transactions`.
    init(_ transactions: [TransactionId]) {
        self.transactions = Set(transactions)
    }

    /// Recorded when it is one of them.
    func sentState(of transaction: TransactionId, in room: RoomId) async -> SentTransactionState {
        transactions.contains(transaction) ? .recorded : .notRecorded
    }
}

/// How a build of version 1 saved a draft: the document alone, with no word of a send.
extension DraftStore {
    /// Upserts `document` as version 1's `save` did.
    func saveAsVersionOne(_ document: RichDocument, for key: TimelineKey) async throws {
        let html = Array(HTMLSerializer.html(document).utf8)
        let row = key.row
        let sealing = keys.key(for: key.account)
        try await database.write { txn throws(StoreFailure) in
            let sealed = try txn.seal(html, column: DraftModule.documentColumn, rowKey: row.sealingKey, with: sealing)
            try txn.execute(versionOneDraftStatement, VersionOneDraftBindings(key: row, document: sealed))
        }
    }
}

/// Version 1's upsert of a draft, before `saved_at`.
/// Inserts or replaces one draft.
/// Account, room, thread and the sealed document.
private let versionOneDraftStatement: some StoreStatement<VersionOneDraftBindings> = DraftModule.statement(
    "INSERT INTO draft (account, room_id, thread, document) VALUES (?, ?, ?, ?) ON CONFLICT (account, room_id, thread) DO UPDATE SET document = excluded.document"
)

/// The key and the sealed document.
private struct VersionOneDraftBindings: SQLBindable {
    /// The row's key.
    let key: DraftRowKey
    let document: SealedBlob

    /// Binds the four columns.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try key.account.bind(to: &cursor)
        try key.room.bind(to: &cursor)
        try key.thread.bind(to: &cursor)
        try document.bind(to: &cursor)
    }
}

/// The draft module as version 1 created it.
private enum DraftModuleVersionOne: SchemaModule {
    /// `uiDraft`.
    static let id = SchemaModuleID.uiDraft
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Version 1's table.
    static let creation = Array(DraftModule.creation.dropLast(DraftModule.versionTwo.count + DraftModule.versionThree.count))
    /// None.
    static let steps: [MigrationStep] = []
}
