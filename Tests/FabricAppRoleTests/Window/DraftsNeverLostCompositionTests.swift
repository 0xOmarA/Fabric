import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricTextLayout
@testable import FabricUI
import Foundation
import Testing

/// Text typed into the message box is never lost by showing another conversation, through the production composition
/// (ES 1.8.6 rule 8): the text goes to the drafts at the switch itself, not only after the 2 s wait; a draft the file
/// cannot take stays in memory, is said in the notice row, and is saved once the file takes it again; Quit asks before
/// such a draft is lost. The file is made to refuse writes through the test file system (`SQLiteTestWorld`) over the
/// data folder's top level, which holds `ui.sqlite`, while the account's store keeps working in a world of its own.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DraftsNeverLostCompositionTests {
    /// Back should restore the empty reply the writer left. Only Tab opts back into the saved text.
    @Test(arguments: [false, true], [false, true])
    func backToAnEmptyReplyKeepsTheOlderDraftSeparate(wait: Bool, resume: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        let keeper = try #require(controller.draftKeeper)
        try await keeper.save(Self.document("Meet at "), for: key)
        let file = ComposerAttachment.file(URL(fileURLWithPath: "/event/schedule.txt"))
        keeper.keepFiles([file], for: key)
        try await open.showRoomWithRows(key.room)
        let before = try #require(controller.pane.composer)
        await open.scene.settle { before.draftRestored }
        before.prepareForReply()
        try #require(before.keepsDraftAside && before.textView.string.isEmpty && before.attachments.isEmpty)
        try await open.showRoomWithRows(open.rooms[1])
        try #require(window.makeFirstResponder(controller.pane.composer?.textView))

        controller.perform(.back)
        if wait {
            await open.scene.settle { open.session.shownRoom == key.room && controller.pane.composer?.draftRestored == true }
        }
        if resume { window.sendEvent(try ComposerFocusRealWindowTests.key("\t", window, code: 48)) }
        window.sendEvent(try ComposerFocusRealWindowTests.key("9", window, code: 25))
        await open.commandsSettled()
        let after = try #require(controller.pane.composer)
        #expect(after.draftKey == key && window.firstResponder === after.textView)
        #expect(after.textView.string == (resume ? "Meet at 9" : "9"))
        #expect(after.attachments == (resume ? [file] : []))
        #expect((after.earlierMessage != nil) == !resume)
        await open.close()
    }

    @Test(arguments: [false, true])
    func sidebarPencilContinuesInTheExactEditor(reply: Bool) async throws {
        let open = try await ThreadsPageCompositionTests.launch()
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let keeper = try #require(controller.draftKeeper)
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: reply ? .thread(root: ThreadsPageCompositionTests.theirs) : .main)
        try await keeper.save(Self.document("For the guide"), for: key)
        try await open.showRoomWithRows(open.rooms[1])
        let list = open.session.list
        await open.scene.settle { open.session.draftCounts[key] == 1 }
        window.layoutIfNeeded()
        let index = try #require(list.row(of: key.room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        row.layoutSubtreeIfNeeded()
        let button = try #require(row.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel()?.hasPrefix("Resume draft, ") == true })
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let target = window.contentView?.hitTest(point)
        #expect(target === button)
        button.performClick(nil)
        window.sendEvent(try ComposerFocusRealWindowTests.key("s", window, code: 1))
        await open.commandsSettled()
        let editor = reply ? controller.threadCard.composer : controller.pane.composer
        let destination = editor?.draftKey
        let focused = window.firstResponder === editor?.textView
        let text = editor?.textView.string
        let other = controller.pane.composer?.textView.string
        await open.close()

        #expect(destination == key && focused)
        #expect(text == "For the guides")
        if reply { #expect(other == "") }
    }

    @Test func aPencilWithSeveralDestinationsOffersOnlyTheRoomsDrafts() async throws {
        let open = try await ThreadsPageCompositionTests.launch()
        let keeper = try #require(open.window.draftKeeper)
        let room = open.rooms[0]
        let main = TimelineKey(account: open.account.key, room: room, thread: .main)
        let reply = TimelineKey(account: open.account.key, room: room, thread: .thread(root: ThreadsPageCompositionTests.theirs))
        try await keeper.save(Self.document("Call the team"), for: main)
        try await keeper.save(Self.document("Ask about the labels"), for: reply)
        try await open.showRoomWithRows(open.rooms[1])
        await open.scene.settle { open.session.draftCounts[main] == 1 && open.session.draftCounts[reply] == 1 }
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        open.session.list.resumeDraft?(room)
        _ = open.window.startNavigation()
        await open.commandsSettled()
        #expect(MenuCard.showing(in: window) == nil)
        open.session.list.resumeDraft?(room)
        await open.scene.settle { MenuCard.showing(in: window) != nil }
        let card = try #require(MenuCard.showing(in: window))
        let options = card.view.cardMenu.items.map(\.title)
        let stayed = open.session.shownRoom == open.rooms[1]
        card.close(.cancelled)
        await open.close()

        #expect(stayed)
        #expect(options.count == 2)
        #expect(options.first == "Call the team")
        #expect(options.last?.contains("Thread") == true && options.last?.contains("Ask about the labels") == true)
    }

    @Test(arguments: [false, true])
    func pickingAnEarlierCardImmediatelyContinuesOnlyThatMessage(alreadyOpen: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[0])
        let writer = try #require(controller.pane.composer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("Where should we meet?", replacementRange: writer.textView.selectedRange())
        try #require(writer.setDraftAside())
        writer.textView.insertText("Make the second show", replacementRange: writer.textView.selectedRange())
        if !alreadyOpen { try await open.showRoomWithRows(open.rooms[1]) }
        controller.presentDraftsPage()
        let page = try #require(controller.draftsPage)
        await open.scene.settle { page.drafts.loaded }
        let cards = page.drafts.rows.compactMap { row -> DraftsPageCard? in
            if case .card(let card) = row { return card }
            return nil
        }
        #expect(cards.map(\.text) == ["Make the second show", "Where should we meet?"])
        if let last = cards.last {
            page.drafts.table.selectRowIndexes(IndexSet(integer: cards.count - 1), byExtendingSelection: false)
            page.drafts.open(last)
            window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
            await open.commandsSettled()
            #expect(controller.pane.composer?.textView.string == "Where should we meet?y")
            #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("Make the second show"))
            #expect(open.session.list.draftCount == 2)
            controller.perform(.back)
            await open.scene.settle { controller.draftsPage?.drafts.loaded == true }
            let restored = try #require(controller.draftsPage?.drafts)
            let selection = restored.table.selectedRow
            let selected = restored.rows.indices.contains(selection) ? restored.rows[selection] : nil
            guard case .card(let chosen) = selected else {
                await open.close()
                Issue.record("Back lost the draft selection")
                return
            }
            #expect(chosen.text == "Where should we meet?y")
        }
        await open.close()
    }

    @Test func deletingAnEarlierCardKeepsTheCurrentMessageAndItsFiles() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let writer = try #require(open.window.pane.composer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("Earlier trip", replacementRange: writer.textView.selectedRange())
        try #require(writer.setDraftAside())
        writer.textView.insertText("Evening trip", replacementRange: writer.textView.selectedRange())
        let file = ComposerAttachment.file(URL(fileURLWithPath: "/night/Tickets.pdf"))
        writer.attach([file])
        open.window.presentDraftsPage()
        let page = try #require(open.window.draftsPage)
        await open.scene.settle { page.drafts.loaded }
        if case .card(let card) = page.drafts.rows.last, card.text == "Earlier trip" {
            open.scene.prompts.confirmation = .confirmed
            page.drafts.delete(card)
            let question = try #require(open.scene.prompts.confirmations.last)
            #expect(question.detail.contains("Earlier trip") && !question.detail.contains("Evening trip"))
            await open.scene.settle { page.drafts.rows.count == 1 }
            #expect(writer.textView.string == "Evening trip" && writer.attachments == [file] && writer.earlierMessage == nil)
            let current = try await open.window.draftKeeper?.drafts(of: open.account.key)
            #expect(current?.first?.document == Self.document("Evening trip") && current?.first?.attachments == [file])
            #expect(current?.first?.hasEarlierMessage == false)
        } else {
            Issue.record("Earlier trip has no independent card")
        }
        await open.close()
    }

    @Test(arguments: [false, true])
    func twoCheckedMessagesNeverDeleteTheThirdOrAnEditUnderTheQuestion(changeDuringConfirmation: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let writer = try #require(open.window.pane.composer)
        let keeper = try #require(open.window.draftKeeper)
        let key = try #require(writer.draftKey)
        await open.scene.settle { writer.draftRestored }
        for name in ["Sunday", "Monday", "Tuesday"] {
            writer.textView.insertText(name, replacementRange: writer.textView.selectedRange())
            if name != "Tuesday" { try #require(writer.setDraftAside(whenOpening: true)) }
        }
        open.window.presentDraftsPage()
        let page = try #require(open.window.draftsPage)
        await open.scene.settle { page.drafts.loaded }
        let rows = page.drafts.rows
        try #require(rows.count == 3)
        page.editButton.performClick(nil)
        for case .card(let card) in rows where card.text != "Monday" { page.drafts.open(card) }
        let prompts = open.scene.prompts
        prompts.holds = true
        page.deleteChosenButton.performClick(nil)
        let pending = try #require(prompts.open("Delete 2 drafts?").first)
        if changeDuringConfirmation {
            try await keeper.save(Self.document("Wednesday instead"), for: key)
            await open.scene.settle { page.drafts.rows.count == 1 }
        }
        pending.answer(.confirmed)
        await open.scene.settle { page.drafts.rows.count == 1 }
        _ = await open.scene.rest()
        let final = try await keeper.drafts(of: open.account.key)
        #expect(final.count == 1 && final.first?.document == Self.document(changeDuringConfirmation ? "Wednesday instead" : "Monday"))
        #expect(final.first?.earlierCount == 0)
        #expect(page.selection.chosen.isEmpty)
        await open.close()
    }

    @Test func answerFirstPollReturnsToItsEditorAndHasNoPlainMessageSend() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let writer = try #require(window.pane.composer)
        let key = try #require(writer.draftKey)
        writer.beginPoll()
        writer.setPollChoice(0, "Studio A")
        writer.setPollChoice(1, "Online")
        writer.choosePollOption(.undisclosed)
        writer.choosePollOption(.multipleAnswers)
        let original = try #require(writer.pollDraft)
        try await open.showRoomWithRows(open.rooms[1])
        #expect(window.pane.composer?.pollDraft == nil)
        try await open.showRoomWithRows(room)
        let editor = try #require(window.pane.composer)
        await open.scene.settle { editor.draftRestored }
        #expect(editor.pollDraft == original)
        editor.textView.insertText("Where?", replacementRange: NSRange(location: 0, length: 0))
        window.presentDraftsPage()
        let page = try #require(window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 1 }
        guard case .card(let card) = try #require(page.drafts.rows.first) else { return }
        #expect(card.text.contains("Poll") && card.text.contains("Where?") && card.needsComposer)
        #expect(!page.sendDraftNow(key))
        #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
        await open.close()
    }

    @Test func eachRoomRecoversItsOwnFilesWithOrWithoutText() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = open.window
        let proof = ComposerAttachment.file(URL(fileURLWithPath: "/proof.pdf"))
        let credits = ComposerAttachment.file(URL(fileURLWithPath: "/credits.txt"))
        try await open.showRoomWithRows(open.rooms[0])
        let first = try #require(window.pane.composer)

        first.attach([proof])
        first.textView.insertText("Proofs", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await open.showRoomWithRows(open.rooms[1])
        let second = try #require(window.pane.composer)

        #expect(second.attachments.isEmpty)
        second.attach([credits])
        try await open.showRoomWithRows(open.rooms[0])
        _ = await open.scene.rest()
        #expect(window.pane.composer?.attachments == [proof])
        #expect(window.pane.composer?.textView.string == "Proofs")
        #expect(window.pane.composerSurface.chips.map(\.content.name) == ["proof.pdf"])
        window.pane.composer?.removeAttachment(at: 0)
        try await open.showRoomWithRows(open.rooms[1])
        _ = await open.scene.rest()
        #expect(window.pane.composer?.attachments == [credits])
        #expect(window.pane.composerSurface.chips.map(\.content.name) == ["credits.txt"])
        try await open.showRoomWithRows(open.rooms[0])
        #expect(window.pane.composer?.attachments.isEmpty == true)
        await open.close()
    }

    @Test func discardingTheCurrentDraftClearsTheCoveredEditorButProtectsAChangedSelection() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let composer = try #require(window.pane.composer)
        let key = try #require(composer.draftKey)
        let keeper = try #require(window.draftKeeper)

        composer.attach([.file(URL(fileURLWithPath: "/one.pdf"))])
        composer.textView.insertText("Caption", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.presentDraftsPage()
        let page = try #require(window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 1 }
        guard case .card(let original) = try #require(page.drafts.rows.first) else { return }

        #expect(original.text.contains("Caption"))
        #expect(original.text.contains("one.pdf"))
        let prompts = open.scene.prompts
        prompts.holds = true
        page.drafts.delete(original)
        let question = try #require(prompts.confirmations.last)
        let pending = try #require(prompts.open(question.message).first)
        composer.attach([.file(URL(fileURLWithPath: "/two.pdf"))])
        #expect(!page.sendDraftNow(key))
        pending.answer(.confirmed)
        _ = await open.scene.rest()
        #expect(keeper.files(for: key)?.names == ["one.pdf", "two.pdf"])
        guard case .card(let updated) = try #require(page.drafts.rows.first) else { return }
        #expect(updated.text.contains("two.pdf"))
        prompts.holds = false
        prompts.confirmation = .confirmed
        page.drafts.delete(updated)
        _ = await open.scene.rest()
        #expect(page.drafts.rows.isEmpty)
        #expect(keeper.files(for: key) == nil)
        #expect(composer.attachments.isEmpty && composer.textView.string.isEmpty)
        await open.close()
    }

    /// Typed into Room 0 and Room 1 shown at once, with no time for the 2 s save: the leaving message box is let go (no
    /// one keeps it alive), the text is already in the drafts at the moment of the switch, the file has it once the
    /// save ran, and back in Room 0 the box shows it.
    @Test func textTypedJustBeforeASwitchIsThereOnComingBack() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = open.window
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        try await open.showRoomWithRows(open.rooms[0])
        weak let leaving = window.pane.composer
        try #require(leaving).textView.insertText("typed just before the switch", replacementRange: NSRange(location: NSNotFound, length: 0))

        await open.openRoom(open.rooms[1])
        let atTheSwitch = try await window.draftKeeper?.draft(for: key).read
        _ = await open.scene.rest()
        let leftAlive = leaving != nil
        let inTheFile = try await Self.file(of: open).draft(for: key).read
        await open.openRoom(open.rooms[0])
        _ = await open.scene.rest()
        let shown = window.pane.composer?.textView.string
        await open.close()

        #expect(atTheSwitch == .saved(Self.document("typed just before the switch")))
        #expect(!leftAlive)
        #expect(inTheFile == .saved(Self.document("typed just before the switch")))
        #expect(shown == "typed just before the switch")
    }

    /// The file refuses every write: the 2 s save fails and the box says so; Room 1 shown and Room 0 again, the text is
    /// back with the same notice; once the file takes writes again, the next try saves it, the notice goes and the file
    /// holds the text. The clock moves only once the composer's 2 s pause is asleep: moved before, the pause began after
    /// the move and the save never came (a whole run of 2026-11-27 read no notice).
    @Test func aDraftTheFileRefusesIsKeptSaidAndSavedLater() async throws {
        var top: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            top = try TestStorage.world(at: scene.paths.root)
            _ = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        }
        let files = try #require(top)
        let window = open.window
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        try await open.showRoomWithRows(open.rooms[0])
        files.fillDisk()
        let composer = try #require(window.pane.composer)
        composer.textView.insertText("kept while the disk is full", replacementRange: NSRange(location: NSNotFound, length: 0))
        await open.scene.waitForSleeper(ahead: .seconds(2))

        await open.scene.time.advance(by: .seconds(2))
        _ = await open.scene.rest()
        let saidAtTheSave = composer.notice
        await open.openRoom(open.rooms[1])
        _ = await open.scene.rest()
        await open.openRoom(open.rooms[0])
        _ = await open.scene.rest()
        let back = (window.pane.composer?.textView.string, window.pane.composer?.notice)
        files.releaseFull()
        await open.scene.time.advance(by: DraftKeeper.longestRetry)
        _ = await open.scene.rest()
        let afterRelease = (window.pane.composer?.notice, window.draftKeeper?.unsavedCount)
        let inTheFile = try await Self.file(of: open).draft(for: key).read
        await open.close()

        #expect(saidAtTheSave == .draftNotSaved)
        #expect(saidAtTheSave?.text == "This draft couldn't be saved on your Mac yet. It stays here, and Fabric keeps trying.")
        #expect(back.0 == "kept while the disk is full")
        #expect(back.1 == .draftNotSaved)
        #expect(afterRelease.0 == nil)
        #expect(afterRelease.1 == 0)
        #expect(inTheFile == .saved(Self.document("kept while the disk is full")))
    }

    /// A failed Quit save names the exact count and the rooms or threads where the drafts were written.
    @Test func quitNamesEveryHeldDraftItCouldIdentify() async throws {
        var top: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            top = try TestStorage.world(at: scene.paths.root)
            _ = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        }
        let files = try #require(top)
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let window = open.window
        let keeper = try #require(window.draftKeeper)
        let composer = try #require(window.pane.composer)
        let root = try EventId("$draft-root:example.org")
        let key = TimelineKey(account: open.account.key, room: room, thread: .thread(root: root))
        files.fillDisk()
        keeper.hold(Self.document("Held reply"), for: key, retryingOn: open.scene.time.timeSource)
        composer.textView.insertText("Held message", replacementRange: NSRange(location: NSNotFound, length: 0))
        open.scene.prompts.confirmation = .cancelled

        let exits = await open.composition.keepDraftsBeforeQuit(.quitFabric)
        let prompt = open.scene.prompts.confirmations.last
        let held = keeper.unsavedCount
        files.releaseFull()
        open.scene.prompts.confirmation = .confirmed
        await open.close()

        #expect(!exits && held == 2)
        #expect(prompt?.message == "2 drafts couldn't be saved on your Mac")
        #expect(prompt?.detail.contains("Room 0") == true && prompt?.detail.contains("Thread in") == true)
        #expect(prompt?.destructive == true && prompt?.defaultButton == .cancel)
    }

    /// Quit while a draft cannot be saved asks first, and Cancel keeps the app open; with every draft saved, Quit asks
    /// nothing about drafts.
    @Test func quitAsksBeforeADraftTheFileRefusesIsLost() async throws {
        var top: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            top = try TestStorage.world(at: scene.paths.root)
            _ = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        }
        let files = try #require(top)
        try await open.showRoomWithRows(open.rooms[0])
        let composer = try #require(open.window.pane.composer)
        let quietQuit = await open.composition.keepDraftsBeforeQuit(.quitFabric)
        let askedBefore = open.scene.prompts.confirmations.count
        files.fillDisk()
        composer.textView.insertText("not saved at quit", replacementRange: NSRange(location: NSNotFound, length: 0))
        open.scene.prompts.confirmation = .cancelled

        let quits = await open.composition.keepDraftsBeforeQuit(.quitFabric)
        let sessionEnds = await open.composition.keepDraftsBeforeQuit(.sessionEnds)
        let asked = open.scene.prompts.confirmations.map(\.message)
        files.releaseFull()
        open.scene.prompts.confirmation = .confirmed
        await open.close()

        #expect(quietQuit)
        #expect(askedBefore == 0)
        #expect(!quits)
        #expect(sessionEnds)
        #expect(asked == ["A draft couldn't be saved on your Mac"])
    }

    @Test(arguments: [false, true], [false, true])
    func sendingFromDraftsHoldsTheWholeMessageIfOneFileChanged(coveredEditor: Bool, removed: Bool) async throws {
        let folder = try TestScratch.newFolder(named: "delivery")
        let price = folder.appending(path: "price.txt")
        let order = folder.appending(path: "order.txt")
        try Data("15".utf8).write(to: price)
        try Data("234".utf8).write(to: order)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let editor = try #require(window.pane.composer)
        let key = try #require(editor.draftKey)
        editor.textView.insertText("Use this price", replacementRange: NSRange(location: 0, length: 0))
        editor.attach([.file(price), .file(order)])
        if !coveredEditor { try await open.showRoomWithRows(open.rooms[1]) }
        window.presentDraftsPage()
        let page = try #require(window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 1 }

        if removed {
            try FileManager.default.removeItem(at: price)
        } else {
            try Data("51".utf8).write(to: price, options: .atomic)
        }
        #expect(page.sendDraftNow(key))
        _ = await open.scene.rest()
        let current = window.pane.composer
        #expect(window.draftsPage == nil)
        #expect(current?.draftKey == key)
        #expect(current?.textView.string == "Use this price")
        #expect(current?.attachments == [.changed("price.txt"), .file(order)])
        #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
        #expect(window.statistics.filesSent == 0)
        await open.close()
    }

    /// Send on a draft's card sends the draft as it stands into its conversation and drops it from the drafts.
    @Test func aDraftCardsSendSendsTheDraftAndDropsIt() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let room = open.rooms[0]
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        let keeper = try #require(window.draftKeeper)
        try await keeper.save(Self.document("sent from the drafts page"), for: key)
        window.presentDraftsPage()
        _ = await open.scene.rest()
        let page = try #require(window.draftsPage)

        let listed = page.sendDraftNow(key)
        let write = await open.scene.transport.firstWrite(under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/")
        _ = await open.scene.rest()
        let left = try await keeper.draft(for: key).read
        await open.close()

        #expect(listed)
        #expect(write != nil)
        #expect(left == DraftRead.none)
    }

    @Test(arguments: [true, false])
    func leavingWhileDraftsIsOpenKeepsALocalCopyAndWithdrawsSend(caption: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = open.window
        let keeper = try #require(window.draftKeeper)
        let room = open.rooms[0]
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        window.pane.pasteboard = board
        board.setString("unchanged", forType: .string)
        let text = "Booking, day 1."
        if caption { try await keeper.save(Self.document(text), for: key) }
        let file = ComposerAttachment.file(URL(fileURLWithPath: "/internal-location/itinerary.pdf"))
        keeper.keepFiles([file], for: key)
        window.presentDraftsPage()
        let page = try #require(window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 1 }
        guard case .card(let first) = try #require(page.drafts.rows.first) else { return }
        #expect(!first.reviewOnly)
        let left = #"{"type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","content":{"membership":"leave"},"event_id":"$left:fabric.test","origin_server_ts":1700000400000}"#
        open.scene.transport.answerOnce(
            .get, AppSceneRestTests.syncPath, status: 200,
            body: #"{"next_batch":"s-left","rooms":{"leave":{"\#(room.rawValue)":{"timeline":{"events":[\#(left)]}}}}}"#)
        await open.scene.settle {
            if case .card(let card) = page.drafts.rows.first { return card.reviewOnly }
            return false
        }
        guard case .card(let card) = try #require(page.drafts.rows.first) else { return }
        #expect(card.reviewOnly)
        #expect(!page.sendDraftNow(key))
        page.drafts.open(card)
        let review = try #require(window.form?.window.contentViewController as? PromptSheet)
        review.cancelButton?.performClick(nil)
        #expect(board.string(forType: .string) == "unchanged")
        page.drafts.edit(card)
        let second = try #require(window.form?.window.contentViewController as? PromptSheet)
        second.confirmButton?.performClick(nil)
        #expect(board.string(forType: .string) == (caption ? text : "itinerary.pdf"))
        #expect(window.form == nil)
        #expect(window.draftsPage === page)
        #expect(keeper.files(for: key)?.items == [file])
        #expect(try await keeper.drafts(of: open.account.key).count == 1)
        #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
        await open.close()
    }

    @Test(arguments: [false, true])
    func searchIsADetourFromSentEvenWhenPreviewingAnotherRoom(preview: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        controller.presentDraftsPage()
        controller.draftsPage?.show(.sent)
        await open.scene.settle { controller.draftsPage?.sent.loaded == true }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        if preview {
            await open.scene.settle { search.page.cards.count == 2 }
            let hit = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
            await open.scene.settled { search.page.choose(hit.result.record.event) }
            await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        }
        await open.scene.settled { controller.searchField.onEscape() }
        #expect(controller.draftsPage?.tab == .sent)
        #expect(open.session.list.selectedRoom == nil)
        #expect(controller.toolbar.navigation.forward == .enabled)
        await open.scene.settled { controller.perform(.forward) }
        #expect(search.isOpen && controller.draftsPage == nil)
        await open.scene.settled { controller.perform(.back) }
        #expect(controller.draftsPage?.tab == .sent)
        controller.perform(.back)
        await open.commandsSettled()
        #expect(controller.draftsPage == nil && open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test func backKeepsTheSentTabAndOpeningADifferentPageDiscardsForward() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        controller.presentDraftsPage()
        controller.draftsPage?.show(.sent)

        try await open.showRoomWithRows(open.rooms[1])
        controller.perform(.back)
        _ = await open.scene.rest()

        #expect(controller.draftsPage?.tab == .sent)
        #expect(controller.history.canStep(.forward))
        controller.presentThreadsPage()
        #expect(!controller.history.canStep(.forward))
        controller.perform(.back)
        #expect(controller.draftsPage?.tab == .sent)
        controller.perform(.back)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        #expect(controller.draftsPage == nil && open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test(arguments: [false, true])
    func typingOnAJumpFromSentKeepsTheDraftIntact(alreadyOpen: Bool) async throws {
        let room = OpensAtFirstUnreadTests.room
        let message = SceneMessage.ownText("$lunch:fabric.test", in: room, body: "One more?", at: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, extra: [message])
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(room)
        let original = try #require(controller.pane.composer)
        await open.scene.settle { original.draftRestored }
        original.textView.insertText("The agenda", replacementRange: original.textView.selectedRange())
        if !alreadyOpen { try await open.showRoomWithRows(open.rooms[1]) }
        controller.presentDraftsPage()
        let page = try #require(controller.draftsPage)
        page.show(.sent)
        await open.scene.settle { page.sent.loaded }
        let card = try #require(page.sent.rows.compactMap { row -> DraftsPageCard? in
            if case .card(let card) = row { return card }
            return nil
        }.first)
        page.sent.open(card)
        window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
        await open.commandsSettled()
        #expect(controller.draftsPage == nil && open.session.shownRoom == room)
        #expect(controller.pane.composer?.textView.string == "y")
        #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("The agenda"))
        #expect(window.firstResponder === controller.pane.composer?.textView)
        await open.close()
    }

    @Test func sentKeepsItsPlaceUntilTheLastMessageClickedIsReadyAndYieldsToOtherPages() async throws {
        let first = try RoomId("!room1:fabric.test")
        let second = try RoomId("!room2:fabric.test")
        let secondEvent = try EventId("$second:fabric.test")
        let messages = [
            SceneMessage.ownText("$first:fabric.test", in: first, body: "one", at: 1_700_000_100_000),
            SceneMessage.ownText(secondEvent.rawValue, in: second, body: "two", at: 1_700_000_200_000),
        ]
        let open = try await OpenWindow.launch(rooms: 3, messages: 3, extra: messages)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        controller.presentDraftsPage()
        let page = try #require(controller.draftsPage)
        page.show(.sent)
        await open.scene.settle { page.sent.loaded }
        let cards = page.sent.rows.compactMap { row -> DraftsPageCard? in
            guard case .card(let card) = row else { return nil }
            return card
        }
        let one = try #require(cards.first { $0.text == "one" })
        let two = try #require(cards.first { $0.text == "two" })

        page.sent.open(one)
        page.sent.open(two)
        let keepsPage = controller.draftsPage === page
        await open.scene.settle { controller.draftsPage == nil }
        let destination = controller.session?.shownRoom
        let hasTarget = controller.timeline.jumpRow(of: secondEvent) != nil
        await open.commandsSettled()
        controller.perform(.back)
        let back = try #require(controller.draftsPage)
        back.sent.open(one)
        controller.presentThreadsPage()
        await open.commandsSettled()

        #expect(keepsPage)
        #expect(destination == second)
        #expect(hasTarget)
        #expect(controller.threadsPage != nil)
        #expect(controller.session?.shownRoom == second)
        await open.close()
    }

    @Test func sentDrawsTheWholeMessageAndKeepsHiddenTextOutOfSpeech() async throws {
        let room = try RoomId("!room1:fabric.test")
        let html = #"<strong>Check</strong> <code>route.name</code><blockquote>Look here</blockquote><pre><code>one\ntwo\nthree\nfour\nfive</code></pre><p>Last stop</p><span data-mx-spoiler>secret</span><details><summary>More</summary>hidden note</details>"#
        let message = SceneMessage(
            room: room, id: "$guide:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"Check","format":"org.matrix.custom.html","formatted_body":"\#(html)"}"#,
            timestamp: 1_700_000_300_000, sender: AppScene.me)
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, extra: [message])
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(controller.window)
        controller.presentDraftsPage(selecting: .sent)
        let page = try #require(controller.draftsPage)
        await open.scene.settle { page.sent.loaded && !page.sent.isEmpty }
        let table = page.sent.table
        let index = try #require(page.sent.rows.firstIndex { $0.id == message.id })
        guard case .card(let card) = page.sent.rows[index] else {
            Issue.record("Missing message")
            await open.close()
            return
        }
        #expect(card.text.contains("Last stop") && card.text.contains("More"))
        #expect(!card.text.contains("secret") && !card.text.contains("hidden note"))
        for width: CGFloat in [1200, 840, 1310] {
            SearchWindowTests.resize(window, to: NSSize(width: width, height: 810))
            let row = try #require(table.rowView(atRow: index, makeIfNecessary: true))
            row.layoutSubtreeIfNeeded()
            let body = try #require(row.subviews.compactMap { $0 as? MessageTextView }.first)
            let text = try #require(body.text)
            #expect(text.attributedString.string.contains("Last stop"))
            #expect(text.codeBlocks.first?.code.contains("five") == true)
            #expect(text.decorations.contains { $0.kind == .inlineCode })
            #expect(text.decorations.contains { $0.kind == .quoteBar })
            #expect(body.hasCoveredSpoiler)
            #expect(body.bounds.height >= text.size.height)
            #expect(body.frame.maxY <= row.bounds.maxY)
            #expect(abs(text.size.width - body.bounds.width) <= 1)
            #expect(body.hitTest(NSPoint(x: body.frame.midX, y: body.frame.midY)) == nil)
        }
        await open.close()
    }

    @Test func sentClickNearTheEndOfALongMessageReturnsToTheSameWords() async throws {
        let room = try RoomId("!room1:fabric.test")
        let event = try EventId("$long:fabric.test")
        let html = (1...48).map { "<p>Stage \($0) · Check the meeting point.</p>" }.joined() + "<p>Last stop: <code>harbour</code></p>"
        let message = SceneMessage(
            room: room, id: event.rawValue, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"Stages","format":"org.matrix.custom.html","formatted_body":"\#(html)"}"#,
            timestamp: 1_700_000_300_000, sender: AppScene.me)
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, extra: [message])
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1230, height: 810))
        controller.presentDraftsPage(selecting: .sent)
        let page = try #require(controller.draftsPage)
        await open.scene.settle { page.sent.loaded && !page.sent.isEmpty }
        _ = await open.scene.rest()
        window.layoutIfNeeded()
        let list = page.sent
        let index = try #require(list.rows.firstIndex { $0.id == message.id })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        let body = try #require(row.subviews.compactMap { $0 as? MessageTextView }.first)
        let clip = list.scroll.contentView
        try #require(row.bounds.height > clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: row.frame.maxY - clip.bounds.height - 8))
        list.scroll.reflectScrolledClipView(clip)
        let anchor = try #require(list.readingPlace)
        let point = body.convert(NSPoint(x: 102, y: body.bounds.maxY - 14), to: nil)
        let hit = try #require(window.contentView?.hitTest(point))
        try #require(hit === row)
        let down = try #require(SearchResultsPointerWindowTests.mouse(.leftMouseDown, at: point, in: window))
        let up = try #require(SearchResultsPointerWindowTests.mouse(.leftMouseUp, at: point, in: window))
        let outside = NSPoint(x: point.x, y: point.y - 100)
        let drag = try #require(SearchResultsPointerWindowTests.mouse(.leftMouseDragged, at: outside, in: window))
        hit.mouseDown(with: down)
        hit.mouseDragged(with: drag)
        hit.mouseUp(with: up)
        #expect(list.selectedID == nil)
        hit.mouseDown(with: down)
        #expect(controller.draftsPage === page && body.text?.decorations.contains { $0.kind == .inlineCode } == true)
        hit.mouseUp(with: up)
        await open.scene.settle { controller.draftsPage == nil }
        await open.commandsSettled()
        #expect(open.session.shownRoom == room)
        let target = try #require(controller.timeline.jumpRow(of: event))
        let frame = controller.timeline.table.rect(ofRow: target)
        #expect(frame.minY >= controller.timeline.table.visibleRect.minY)
        controller.perform(.back)
        await open.scene.settle { controller.draftsPage?.sent.loaded == true }
        _ = await open.scene.rest()
        window.layoutIfNeeded()
        #expect(controller.draftsPage?.sent.readingPlace == anchor)
        #expect(controller.draftsPage?.sent.selectedID == message.id)
        await open.close()
    }

    @Test func sentShowsTheFormattedCaptionAndFileNameTogether() async throws {
        let room = try RoomId("!room0:fabric.test")
        let message = SceneMessage(
            room: room, id: "$map:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.file","url":"mxc://fabric.test/maps","filename":"tour.pdf","body":"New route","format":"org.matrix.custom.html","formatted_body":"New <code>route</code>"}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.me)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [message])
        try await open.showRoomWithRows(room)
        open.window.presentDraftsPage(selecting: .sent)
        let page = try #require(open.window.draftsPage)
        await open.scene.settle { page.sent.loaded }
        let card = try #require(page.sent.rows.compactMap { row -> DraftsPageCard? in
            if case .card(let card) = row { return card }
            return nil
        }.first)
        #expect(card.text.contains("New route") && card.text.contains("tour.pdf"))
        let body = try #require(card.body)
        let lines = body.lines(at: try LayoutWidth(points: 500))
        #expect(lines.decorations.contains { $0.kind == .inlineCode })
        await open.close()
    }


    @Test func aSentReplyOpensWithItsConversationAndCannotReplaceANewerSelection() async throws {
        let open = try await ThreadsPageCompositionTests.launch()
        let window = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(open.rooms[1])
        window.presentDraftsPage()
        let page = try #require(window.draftsPage)
        page.show(.sent)
        await open.scene.settle { page.sent.loaded }
        let reply = try #require(page.sent.rows.compactMap { row -> DraftsPageCard? in
            guard case .card(let card) = row, card.inThread else { return nil }
            return card
        }.first)

        let shell = try #require(window.window)
        shell.layoutIfNeeded()
        let index = try #require(page.sent.rows.firstIndex { $0.id == reply.id })
        let row = try #require(page.sent.table.rowView(atRow: index, makeIfNecessary: true))
        let body = try #require(row.subviews.compactMap { $0 as? MessageTextView }.first)
        let point = body.convert(NSPoint(x: 8, y: 10), to: nil)
        let hit = try #require(shell.contentView?.hitTest(point))
        try #require(hit === row)
        hit.mouseDown(with: try #require(SearchResultsPointerWindowTests.mouse(.leftMouseDown, at: point, in: shell)))
        hit.mouseUp(with: try #require(SearchResultsPointerWindowTests.mouse(.leftMouseUp, at: point, in: shell)))
        let held = window.draftsPage === page
        await open.scene.settle { window.draftsPage == nil }
        let together = window.timeline.jumpRow(of: ThreadsPageCompositionTests.theirs) != nil && window.inspector.content == .thread(room, root: ThreadsPageCompositionTests.theirs)
        await open.commandsSettled()
        let target = window.threadCard.timeline.jumpRow(of: try EventId("$theirs-1:fabric.test"))
        window.perform(.back)
        await open.scene.settle { window.draftsPage?.sent.loaded == true }
        try await open.showRoomWithRows(open.rooms[1])
        window.perform(.back)
        await open.scene.settle { window.draftsPage?.sent.loaded == true }
        window.draftsPage?.sent.open(reply)
        window.presentThreadsPage()
        await open.commandsSettled()

        #expect(held && together)
        #expect(target != nil)
        #expect(window.threadsPage != nil)
        #expect(open.session.shownRoom == open.rooms[1])
        await open.close()
    }

    @Test(arguments: [false, true])
    func theFirstFrameOfAPersonalPageHasItsListAndProtectsTheOutgoingDraft(inThreads: Bool) async throws {
        let open = try await ThreadsPageCompositionTests.launch()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let editor = try #require(controller.pane.composer)
        await open.scene.settle { editor.draftRestored }
        try #require(window.makeFirstResponder(editor.textView))
        editor.textView.insertText("Leave this unfinished", replacementRange: editor.textView.selectedRange())
        let card = controller.conversationCard.view
        if inThreads { controller.presentThreadsPage() }
        else { controller.presentDraftsPage() }
        let target = try #require(controller.threadsPage?.view ?? controller.draftsPage?.view)
        #expect(!target.isDescendant(of: card) && !controller.pane.view.isHidden)
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", window, modifiers: .function, code: 125))
        await open.scene.settle { target.isDescendant(of: card) }
        let table: NSTableView? = inThreads ? controller.threadsPage?.threads.table : controller.draftsPage?.drafts.table
        #expect((table?.numberOfRows ?? 0) > 0)
        #expect((table?.selectedRow ?? -1) >= 0 && window.firstResponder === table)
        if inThreads, let table, table.selectedRow >= 0 {
            window.layoutIfNeeded()
            let first = try #require(table.rowView(atRow: table.selectedRow, makeIfNecessary: true) as? TimelineRowView)
            #expect(first.textView.text != nil)
        }
        #expect(!card.isAccessibilityHidden())
        controller.perform(.back)
        await open.commandsSettled()
        #expect(editor.textView.string == "Leave this unfinished")
        #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
        await open.close()
    }

    @Test func returningToAnInvalidatedSentPageWaitsForRowsAndYieldsToNewNavigation() async throws {
        let room = try RoomId("!room0:fabric.test")
        let message = SceneMessage.ownText("$latest:fabric.test", in: room, body: "latest", at: 1_700_000_120_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: [message])
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        controller.presentDraftsPage()
        controller.draftsPage?.show(.sent)
        await open.scene.settle { controller.draftsPage?.sent.loaded == true }
        _ = await open.scene.rest()
        try await open.showRoomWithRows(open.rooms[1])
        let held = open.session.heldSent
        let first = try #require(held)
        first.retry()

        controller.perform(.back)
        let keptRoom = !controller.pane.view.isHidden && controller.session?.shownRoom == open.rooms[1]
        await open.scene.settle { controller.draftsPage?.view.isDescendant(of: controller.conversationCard.view) == true }
        let ready = controller.draftsPage?.sent.loaded == true
        await open.scene.settle { controller.draftsPage?.sent.loaded == true }
        _ = await open.scene.rest()
        try await open.showRoomWithRows(open.rooms[0])
        let again = open.session.heldSent
        let next = try #require(again)
        next.retry()
        controller.perform(.back)
        controller.presentThreadsPage()
        _ = await open.scene.rest()

        #expect(keptRoom)
        #expect(ready)
        #expect(controller.threadsPage != nil && controller.draftsPage == nil)
        await open.close()
    }

    @Test func backToSentPreservesSelectionAndScrollBeyondItsFirstFiftyMessages() async throws {
        let room = try RoomId("!room0:fabric.test")
        let messages = (0..<76).map { index in
            SceneMessage.ownText("$s\(index):fabric.test", in: room, body: "Review \(index)", at: 1_700_000_100_000 + Int64(index))
        }
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: messages)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        controller.presentDraftsPage()
        let page = try #require(controller.draftsPage)
        page.show(.sent)
        await open.scene.settle { page.sent.loaded }
        page.sent.loadMore()
        await open.scene.settle { page.sent.rows.count > 70 }
        let list = page.sent
        try #require(list.rows.count > 70)
        list.table.scrollRowToVisible(69)
        list.table.selectRowIndexes(IndexSet(integer: 68), byExtendingSelection: false)
        _ = await open.scene.rest()
        let anchor = try #require(list.readingPlace)
        let selected = try #require(list.selectedID)

        try await open.showRoomWithRows(open.rooms[1])
        controller.perform(.back)
        let immediate = controller.draftsPage?.sent.rows.count
        await open.scene.settle { controller.draftsPage?.sent.loaded == true }
        _ = await open.scene.rest()
        let restored = try #require(controller.draftsPage?.sent)

        #expect(immediate == list.rows.count)
        #expect(restored.rows.count == list.rows.count)
        #expect(restored.readingPlace == anchor)
        #expect(restored.selectedID == selected)
        await open.close()
    }

    /// Changing tabs with the list focused must never move the keyboard into global search.
    @Test(arguments: [false, true])
    func switchingFromAFocusedDraftHandsTheKeyboardToSent(hasSent: Bool) async throws {
        let room = try RoomId("!room0:fabric.test")
        let messages = hasSent ? [SceneMessage.ownText("$sent:fabric.test", in: room, body: "Sent draft", at: 1_700_000_100_000)] : []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: messages)
        let window = open.window
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        let keeper = try #require(window.draftKeeper)
        try await keeper.save(Self.document("Draft for tomorrow"), for: key)
        window.presentDraftsPage()
        let page = try #require(window.draftsPage)
        await open.scene.settle { page.drafts.loaded && page.sent.loaded }
        page.focus()
        let startedInDrafts = window.window?.firstResponder === page.drafts.table
        page.show(.sent)
        let responder = window.window?.firstResponder
        let stayedOnPage = hasSent ? responder === page.sent.table : responder === page.view
        page.show(.drafts)
        let returned = window.window?.firstResponder === page.drafts.table
        await open.close()
        #expect(startedInDrafts)
        #expect(stayedOnPage)
        #expect(returned)
    }

    @Test func evenOneDraftKeepsTheAddressThatDistinguishesItsRoomInHome() async throws {
        let printRoom = try RoomId("!print:fabric.test")
        let webRoom = try RoomId("!web:fabric.test")
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            for (room, alias) in [(printRoom, "#print"), (webRoom, "#web")] {
                let address = SceneState(type: "m.room.canonical_alias", content: #"{"alias":"\#(alias):fabric.test"}"#)
                try await scene.join([SceneRoom(room: room, name: "Editorial", state: [address])], in: account.key)
            }
        }
        await open.waitUntilOwned()
        await open.scene.settle { open.session.list.displayed.count == 2 }
        let key = TimelineKey(account: open.account.key, room: webRoom, thread: .main)
        try await #require(open.window.draftKeeper).save(Self.document("Please send the updated copy."), for: key)
        open.window.presentDraftsPage()
        let page = try #require(open.window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 1 }
        guard case .card(let card) = try #require(page.drafts.rows.first) else { return }
        #expect(card.address?.text == "#web")
        open.scene.prompts.confirmation = .cancelled
        page.drafts.delete(card)
        let prompt = try #require(open.scene.prompts.confirmations.last)
        #expect(prompt.detail.contains("Editorial") && prompt.detail.contains("#web:fabric.test"))
        #expect(!prompt.detail.contains("#print"))
        await open.close()
    }

    @Test func aSingleReplyCanBeResumedFromItsRoomWithoutHoveringOrOpeningTheWorkspaceDrafts() async throws {
        let open = try await ThreadsPageCompositionTests.launch()
        let window = open.window
        let keeper = try #require(window.draftKeeper)
        let room = open.rooms[0]
        let root = ThreadsPageCompositionTests.theirs
        let key = TimelineKey(account: open.account.key, room: room, thread: .thread(root: root))
        try await keeper.save(Self.document("Count me in."), for: key)
        try await open.showRoomWithRows(open.rooms[1])
        let pencil = window.pane.composerSurface.draftsButton
        #expect(!pencil.isEnabled)
        try await open.showRoomWithRows(room)
        await open.scene.settle { pencil.isEnabled }
        pencil.performClick(nil)
        await open.scene.settle { window.threadCard.composer?.textView.string == "Count me in." }
        #expect(window.inspector.content == .thread(room, root: root))
        #expect(window.draftsPage == nil)
        #expect(window.pane.composer?.textView.string == "")
        window.closeThread()
        let second = TimelineKey(account: open.account.key, room: room, thread: .thread(root: ThreadsPageCompositionTests.others))
        try await keeper.save(Self.document("See you there."), for: second)
        await open.scene.settle { window.pane.composerSurface.draftCounts[second] != nil }
        pencil.performClick(nil)
        await open.scene.settle { window.draftsPage?.drafts.rows.count == 2 }
        await open.close()
    }

    /// Two drafts sent to the same room need their parent to tell them apart.
    @Test func theParentNamesTheReplyOnItsCardAndInItsDeleteQuestion() async throws {
        let open = try await ThreadsPageCompositionTests.launch()
        let keeper = try #require(open.window.draftKeeper)
        let room = try #require(open.rooms.first)
        for root in [ThreadsPageCompositionTests.theirs, ThreadsPageCompositionTests.others] {
            let key = TimelineKey(account: open.account.key, room: room, thread: .thread(root: root))
            try await keeper.save(Self.document("Count me in."), for: key)
        }
        open.window.presentDraftsPage()
        let page = try #require(open.window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 2 }
        let prompts = open.scene.prompts
        prompts.confirmation = .cancelled
        var parents: [String] = []
        for case .card(let card) in page.drafts.rows {
            let parent = try #require(card.parent)
            parents.append(parent)
            page.drafts.delete(card)
            let question = try #require(prompts.confirmations.last)
            #expect(question.detail.contains(parent))
            #expect(question.defaultButton == .cancel)
        }
        #expect(parents.contains { $0.contains("lunch at noon?") })
        #expect(parents.contains { $0.contains("anyone around?") })
        #expect(try await keeper.drafts(of: open.account.key).count == 2)
        await open.close()
    }

    @Test func escapeOnDraftsAndSentNeverFallsThroughToTheRoom() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let writer = try #require(controller.pane.composer)
        let window = try #require(controller.window)
        let escape = try #require(WindowFocusOrderTests.escape(in: window))
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("For tomorrow", replacementRange: writer.textView.selectedRange())
        controller.presentDraftsPage()
        let page = try #require(controller.draftsPage)
        await open.scene.settle { page.drafts.loaded }
        page.editButton.performClick(nil)
        page.focus()
        window.sendEvent(escape)
        #expect(!page.selection.editing)
        page.drafts.table.selectRowIndexes([0], byExtendingSelection: false)
        window.sendEvent(escape)
        window.sendEvent(escape)
        #expect(page.drafts.table.selectedRow == -1)
        page.show(.sent)
        await open.scene.settle { page.sent.loaded }
        page.focus()
        window.sendEvent(escape)
        #expect(controller.draftsPage === page && page.tab == .sent)
        #expect(writer.textView.string == "For tomorrow")
        await open.close()
    }

    /// Cancel keeps the selection, and only unchanged drafts are removed if the user confirms.
    @Test func discardingDraftsAsksAndKeepsNewerEdits() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let keeper = try #require(open.window.draftKeeper)
        let keys = open.rooms.map { TimelineKey(account: open.account.key, room: $0, thread: .main) }
        for key in keys { try await keeper.save(Self.document("Ready for review"), for: key) }
        open.window.presentDraftsPage()
        let page = try #require(open.window.draftsPage)
        await open.scene.settle { page.drafts.rows.count == 2 }
        page.editButton.performClick(nil)
        for case .card(let card) in page.drafts.rows { page.drafts.open(card) }
        let prompts = open.scene.prompts
        prompts.confirmation = .cancelled
        page.deleteChosenButton.performClick(nil)
        let question = try #require(prompts.confirmations.last)
        #expect(question.destructive)
        #expect(question.defaultButton == .cancel)
        #expect(question.message == "Delete 2 drafts?")
        #expect(page.selection.chosen == Set(page.drafts.rows.map(\.id)))
        #expect(try await keeper.drafts(of: open.account.key).count == 2)

        prompts.holds = true
        page.deleteChosenButton.performClick(nil)
        let pending = try #require(prompts.open(question.message).first)
        let revision = Self.document("Edited while the question was open")
        try await keeper.save(revision, for: keys[0])
        await open.scene.settle { page.drafts.rows.contains { row in
            if case .card(let card) = row { return card.text == "Edited while the question was open" }
            return false
        } }
        pending.answer(.confirmed)
        await open.scene.settle { page.drafts.rows.count == 1 }
        let kept = try await keeper.draft(for: keys[0]).read
        let removed = try await keeper.draft(for: keys[1]).read
        await open.close()
        #expect(kept == .saved(revision))
        #expect(removed == .none)
    }

    /// One paragraph of `text`.
    static func document(_ text: String) -> RichDocument {
        RichDocument(blocks: [.paragraph([.text(text)])])
    }

    /// The drafts file itself, read with the account's own key.
    static func file(of open: OpenWindow) throws -> DraftStore {
        let process = try #require(open.composition.process)
        let custodian = process.environment.custodian
        return DraftStore(database: process.uiState.database, keys: DraftSealingKeys { custodian.sealingKey(for: $0) })
    }
}
