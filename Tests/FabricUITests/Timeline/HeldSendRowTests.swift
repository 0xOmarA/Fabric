import AppKit
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricSync

/// A send held because it waited for a connection for over an hour, and Delete on a message still waiting (DESIGN
/// 3.12.3): the held row's line "Not sent. There was no connection for over an hour." with Send Now and Delete, the same
/// line under a message whose reaction, edit or deletion is held, drawn in the real timeline window; Delete offered only
/// while the cancel would be honoured.
@MainActor
@Suite(.scratchDirectory)
struct HeldSendRowTests {
    /// A held message: the line's words, Send Now inline then Delete, the fix menu's Send Now, Delete Message and Copy
    /// with the reason, the VoiceOver line and custom actions; Send Now and Delete reach the timeline with the row.
    @Test func heldMessageOffersSendNowAndDelete() throws {
        // Arrange
        let row = try TranscriptSendingTests.echo("held", phase: .queued, queue: .parked(.noConnection))
        let handler = SendingRowHandler()
        let view = TranscriptSendingTests.rowView(showing: row, handler: handler)

        // Act
        let words = view.drawnLines.first { $0.style == .failure }?.text
        view.inlineFixButton?.performClick(nil)
        view.inlineDeleteButton?.performClick(nil)
        let menu = try #require(view.fixMenu)
        let custom = view.accessibilityCustomActions()?.map(\.name)
        let line = view.failureLineElement?.accessibilityLabel()

        // Assert
        #expect(words == "Not sent. There was no connection for over an hour.")
        #expect(view.inlineFixButton?.title == "Send Now")
        #expect(view.inlineDeleteButton?.title == "Delete" && view.inlineDeleteButton?.accessibilityLabel() == "Delete Message")
        #expect(menu.items.map(\.title).prefix(3) == ["Send Now", "Delete Message", "Copy"])
        #expect(handler.performed == [.sendNow, .deleteUnsent])
        #expect(custom == ["Send Now", "Delete Message", "Copy"])
        #expect(line == "Not sent. There was no connection for over an hour. Fabric held this message. It goes only if you choose Send Now.")
    }

    /// A held message an older version of Fabric queued (U-A-1): its line says so, not the hour without a connection, with
    /// the same Send Now and Delete, and VoiceOver hears why it was held.
    @Test func aMessageAnOlderVersionQueuedSaysSo() throws {
        // Arrange
        let row = try TranscriptSendingTests.echo("older", phase: .queued, queue: .parked(.noConnection), writtenInOlderVersion: true)
        let view = TranscriptSendingTests.rowView(showing: row, handler: SendingRowHandler())

        // Act
        let words = view.drawnLines.first { $0.style == .failure }?.text
        let line = view.failureLineElement?.accessibilityLabel()

        // Assert
        #expect(words == "Not sent: it was written in an older version of Fabric.")
        #expect(view.inlineFixButton?.title == "Send Now")
        #expect(view.inlineDeleteButton?.title == "Delete")
        #expect(
            line
                == "Not sent: it was written in an older version of Fabric. An older version of Fabric queued this, perhaps long ago, so Fabric held it. It goes only if you choose Send Now.")
    }

    /// A held room act an older version queued says so; one it can no longer do says that instead.
    @Test func aRoomActAnOlderVersionQueuedSaysSo() throws {
        // Arrange
        let older = HeldAct(intent: IntentID.random(), act: .invite(try UserId("@ava:example.org")), standing: .stillPossible, reach: .nothingLeft, writtenInOlderVersion: true)
        let gone = HeldAct(intent: older.intent, act: older.act, standing: .noLongerPossible, reach: .nothingLeft, writtenInOlderVersion: true)

        // Act
        let words = [HeldActWords.line(of: older), HeldActWords.reason(of: older), HeldActWords.line(of: gone)]

        // Assert
        #expect(
            words == [
                "Not done: it was written in an older version of Fabric.",
                "An older version of Fabric queued this, perhaps long ago, so Fabric held it. It's done only if you choose Try Again.",
                "Not done, and it can't be done any more.",
            ])
    }

    /// A held message whose request may have left this Mac offers Send Now and no Delete: the cancel would be refused
    /// (`too_late_to_cancel`), so the row never shows a Delete it cannot honour.
    @Test func heldMessageThatMayHaveLeftOffersNoDelete() throws {
        // Arrange
        var item = try TranscriptSendingTests.echoItem("left", phase: .queued, queue: .parked(.noConnection))
        item.withdrawal = .tooLate

        // Act
        let fixes = try #require(SendingFixes(item, server: "example.org"))

        // Assert
        #expect(fixes.inline == .sendNow)
        #expect(fixes.actions == [.sendNow, .copy])
    }

    /// A message still waiting to be sent has Delete in its menu ("Delete message", in red, last) and in its VoiceOver
    /// actions while the cancel would be honoured; not once its request may have left, and a waiting file keeps Cancel
    /// Upload in its place.
    @Test func waitingMessageHasDeleteInItsMenu() throws {
        // Arrange
        let waiting = try TranscriptSendingTests.echo("waiting", phase: .queued, pendingLook: .shown)
        var mayHaveLeft = try TranscriptSendingTests.echoItem("left", phase: .queued)
        mayHaveLeft.withdrawal = .tooLate
        let leftRow = TimelineItem(id: .item(.outgoing(mayHaveLeft.transaction)), content: .outgoing(mayHaveLeft))
        let file = try TranscriptSendingTests.echo("file", phase: .queued, media: .file)
        let context = TranscriptSendingTests.context()

        // Act
        let actions = TimelineRowAction.available(for: waiting, in: context)
        let groups = MessageMenu.groups(of: actions)
        let custom = TranscriptSendingTests.rowView(showing: waiting).accessibilityCustomActions()?.map(\.name)
        let leftActions = TimelineRowAction.available(for: leftRow, in: context)
        let fileActions = TimelineRowAction.available(for: file, in: context)

        // Assert
        #expect(actions == [.copy, .deleteUnsent])
        #expect(groups.last?.map(\.title) == ["Delete message"])
        #expect(groups.last?.first?.destructive == true)
        #expect(custom == ["Copy", "Delete Message"])
        #expect(!leftActions.contains(.deleteUnsent))
        #expect(fileActions.contains(.cancelUpload) && !fileActions.contains(.deleteUnsent))
    }

    /// A message whose reaction, edit or deletion is held shows the line naming what was not sent, with Send Now and
    /// Delete; its Delete is the plain "Delete" for VoiceOver (it removes the held act, never the message), and both act
    /// on the held act's transaction.
    @Test(arguments: [HeldRelationKind.reaction, .edit, .deletion])
    func messageWithAHeldActShowsTheSameLine(_ kind: HeldRelationKind) throws {
        // Arrange
        let held = HeldRelation(transaction: try TransactionId("held-act"), kind: kind, withdrawal: .possible)
        let row = try Self.message(held: held)
        let handler = SendingRowHandler()
        let view = TranscriptSendingTests.rowView(showing: row, handler: handler)

        // Act
        let words = view.drawnLines.first { $0.style == .failure }?.text
        view.inlineFixButton?.performClick(nil)
        view.inlineDeleteButton?.performClick(nil)
        let label = view.failureLineElement?.accessibilityLabel()

        // Assert
        let noun = switch kind {
        case .reaction: "Reaction"
        case .edit: "Edit"
        case .deletion: "Deletion"
        }
        #expect(words == "\(noun) not sent. There was no connection for over an hour.")
        #expect(view.inlineFixButton?.title == "Send Now")
        #expect(view.inlineDeleteButton?.accessibilityLabel() == "Delete")
        #expect(handler.performed == [.sendNow, .deleteUnsent])
        #expect(SendingFixes.transaction(of: row) == held.transaction)
        #expect(label?.hasPrefix("\(noun) not sent. There was no connection for over an hour. Fabric held this") == true)
    }

    /// A reaction, edit or deletion an older version of Fabric queued: the message's line names it and says an older
    /// version wrote it, with Send Now and Delete; VoiceOver hears why it was held.
    @Test(arguments: [HeldRelationKind.reaction, .edit, .deletion])
    func aHeldActAnOlderVersionQueuedOnAMessageSaysSo(_ kind: HeldRelationKind) throws {
        // Arrange
        let held = HeldRelation(transaction: try TransactionId("older-act"), kind: kind, withdrawal: .possible, writtenInOlderVersion: true)
        let view = TranscriptSendingTests.rowView(showing: try Self.message(held: held), handler: SendingRowHandler())

        // Act
        let words = view.drawnLines.first { $0.style == .failure }?.text
        let label = view.failureLineElement?.accessibilityLabel()

        // Assert
        let noun = switch kind {
        case .reaction: "Reaction"
        case .edit: "Edit"
        case .deletion: "Deletion"
        }
        #expect(words == "\(noun) not sent: it was written in an older version of Fabric.")
        #expect(view.inlineFixButton?.title == "Send Now")
        #expect(
            label
                == "\(noun) not sent: it was written in an older version of Fabric. An older version of Fabric queued this, perhaps long ago, so Fabric held it. It goes only if you choose Send Now.")
    }

    /// In the real timeline window, a held message's row draws its line with Send Now and Delete inside the text column
    /// and inside the row, below the message, in the table's layout; pressing them hands the window the row.
    @Test func heldMessageRowInTheWindow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!held:example.org")
        try await store.join(room, name: "Held", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(3, in: room))
        let echoes = HeldEcho(room: room)
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, echoes: echoes, clock: ListsFixedClock(instant: ServerInstant(milliseconds: 1_700_000_200_000)))
        window.timeline.show(model, history: window.pagination)
        let id = TimelineRowID.item(.outgoing(echoes.transaction))
        await Self.run(window) { window.timeline.displayed.contains { $0.id == id } }

        // Act
        let view = try #require(window.rowViews().first { $0.value.item?.id == id }?.value)
        let words = try #require(view.drawnLines.first { $0.style == .failure })
        let send = try #require(view.inlineFixButton)
        let delete = try #require(view.inlineDeleteButton)
        send.performClick(nil)
        delete.performClick(nil)

        // Assert
        Self.expectLineInside(view, words: words, send: send, delete: delete)
        #expect(words.text == "Not sent. There was no connection for over an hour.")
        #expect(window.actions.performed == [PerformedAction(action: .sendNow, row: id), PerformedAction(action: .deleteUnsent, row: id)])
        window.close()
        await store.release()
    }

    /// In the real timeline window, a message whose reaction the queue holds for want of a connection (read from the
    /// store as the app reads it) draws "Reaction not sent…" with Send Now and Delete in its row's layout, and the row
    /// hands the window the held reaction's transaction.
    @Test func messageWithAHeldReactionInTheWindow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!reacted:example.org")
        try await store.join(room, name: "Reacted", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(3, in: room))
        let target = try EventId("$w1-reacted")
        let reaction = try TransactionId("held-reaction")
        try await store.holdReaction(on: target, in: room, transaction: reaction)
        let window = TimelineWindow(store: store)
        let id = TimelineRowID.item(.event(target))

        // Act
        _ = await window.show(room)
        await Self.run(window) { window.timeline.displayed.contains { $0.id == id && SendingFixes.heldWords(of: $0) != nil } }
        let view = try #require(window.rowViews().first { $0.value.item?.id == id }?.value)
        let words = try #require(view.drawnLines.first { $0.style == .failure })
        let send = try #require(view.inlineFixButton)
        let delete = try #require(view.inlineDeleteButton)
        send.performClick(nil)
        let item = try #require(view.item)

        // Assert
        Self.expectLineInside(view, words: words, send: send, delete: delete)
        #expect(words.text == "Reaction not sent. There was no connection for over an hour.")
        #expect(window.actions.performed == [PerformedAction(action: .sendNow, row: id)])
        #expect(SendingFixes.transaction(of: item) == reaction)
        window.close()
        await store.release()
    }

    /// In the real timeline window, a waiting message whose Delete the queue refused: once the window notes the refusal,
    /// the row says "Too late to delete: it may already have been sent." in grey under it, its menu and VoiceOver actions
    /// offer no Delete, and VoiceOver hears the sentence; before, it offered Delete.
    @Test func aRefusedDeleteSaysSoAndTheRowOffersNoDelete() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!refused:example.org")
        try await store.join(room, name: "Refused", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(2, in: room))
        let echoes = WaitingEcho(room: room)
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, echoes: echoes, clock: ListsFixedClock(instant: ServerInstant(milliseconds: 1_700_000_200_000)))
        window.timeline.show(model, history: window.pagination)
        let id = TimelineRowID.item(.outgoing(echoes.transaction))
        await Self.run(window) { window.timeline.displayed.contains { $0.id == id } }
        let before = try #require(window.timeline.displayed.first { $0.id == id })
        let context = TranscriptSendingTests.context()

        // Act
        model.noteRefusedDelete(echoes.transaction)
        await Self.run(window) {
            guard case .outgoing(let echo)? = window.timeline.displayed.first(where: { $0.id == id })?.content else {
                return false
            }
            return echo.deleteRefused == .tooLate
        }
        let after = try #require(window.timeline.displayed.first { $0.id == id })
        let view = try #require(window.rowViews().first { $0.value.item?.id == id }?.value)
        let words = view.drawnLines.first { $0.text == "Too late to delete: it may already have been sent." }
        let label = view.accessibilityLabel()

        // Assert
        #expect(TimelineRowAction.available(for: before, in: context).contains(.deleteUnsent))
        #expect(!TimelineRowAction.available(for: after, in: context).contains(.deleteUnsent))
        #expect(words?.style == .secondary)
        #expect(view.inlineDeleteButton == nil || view.inlineDeleteButton?.isHidden == true)
        #expect(label?.hasSuffix("Too late to delete: it may already have been sent.") == true)
        window.close()
        await store.release()
    }

    /// In the real timeline window, an invitation made offline that waited an hour: its row says what it was ("Invite
    /// @ava:example.org"), the line "Not done. There was no connection for over an hour." with Try Again and Delete inside
    /// the row, both handed to the window with the row; VoiceOver hears the line, and the Delete is the plain "Delete". An
    /// act whose time passed (the account left) offers Delete alone.
    @Test func aHeldActShowsItsLineInTheConversation() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!acts:example.org")
        try await store.join(room, name: "Acts", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(2, in: room))
        let act = HeldAct(intent: IntentID.random(), act: .invite(try UserId("@ava:example.org")), standing: .stillPossible, reach: .nothingLeft)
        let echoes = HeldActEcho(room: room, act: act)
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, echoes: echoes, clock: ListsFixedClock(instant: ServerInstant(milliseconds: 1_700_000_200_000)))
        window.timeline.show(model, history: window.pagination)
        let id = TimelineRowID.item(.outgoing(act.rowTransaction))
        await Self.run(window) { window.timeline.displayed.contains { $0.id == id } }

        // Act
        let view = try #require(window.rowViews().first { $0.value.item?.id == id }?.value)
        let words = try #require(view.drawnLines.first { $0.style == .failure })
        let send = try #require(view.inlineFixButton)
        let delete = try #require(view.inlineDeleteButton)
        send.performClick(nil)
        delete.performClick(nil)
        let label = TranscriptSendingTests.withoutIsolates(view.accessibilityLabel() ?? "")
        let line = view.failureLineElement?.accessibilityLabel()
        let gone = HeldAct(intent: act.intent, act: act.act, standing: .noLongerPossible, reach: .nothingLeft)
        var goneEcho = OutgoingEchoItem(transaction: gone.rowTransaction, kind: .stateChange, body: nil, phase: .queued, queue: .parked(.noConnection))
        goneEcho.heldAct = gone
        let goneFixes = try #require(SendingFixes(goneEcho, server: "example.org"))

        // Assert
        Self.expectLineInside(view, words: words, send: send, delete: delete)
        #expect(words.text == "Not done. There was no connection for over an hour.")
        #expect(label.contains("Invite @ava:example.org"))
        #expect(send.title == "Try Again")
        #expect(delete.accessibilityLabel() == "Delete")
        #expect(window.actions.performed == [PerformedAction(action: .tryAgain, row: id), PerformedAction(action: .deleteUnsent, row: id)])
        #expect(line == "Not done. There was no connection for over an hour. Fabric held this. It's done only if you choose Try Again.")
        #expect(goneFixes.actions == [.deleteUnsent])
        #expect(goneFixes.inline == nil)
        window.close()
        await store.release()
    }

    /// In the real timeline window, a rename still waiting behind a message the server refused: its row says what it is
    /// ("Rename this conversation") and, in grey, "Waiting behind a message that was not sent", with no failure
    /// line and no Try Again; its menu and VoiceOver offer Delete, which hands the window the row, and VoiceOver hears
    /// the wait.
    @Test func aRoomActWaitingBehindAFailedMessageSaysSo() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!waiting-act:example.org")
        try await store.join(room, name: "Waiting", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(2, in: room))
        let act = HeldAct(
            intent: IntentID.random(), act: .setting(try EventType("m.room.name")), standing: .stillPossible, reach: .nothingLeft, wait: .behind(.message))
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, echoes: HeldActEcho(room: room, act: act), clock: ListsFixedClock(instant: ServerInstant(milliseconds: 1_700_000_200_000)))
        window.timeline.show(model, history: window.pagination)
        let id = TimelineRowID.item(.outgoing(act.rowTransaction))
        await Self.run(window) { window.timeline.displayed.contains { $0.id == id } }

        // Act
        let view = try #require(window.rowViews().first { $0.value.item?.id == id }?.value)
        let lines = view.drawnLines.map(\.text)
        let failure = view.drawnLines.first { $0.style == .failure }
        let actions = view.accessibilityCustomActions() ?? []
        actions.first { $0.name == "Delete" }.map { _ = $0.handler?() }
        let label = TranscriptSendingTests.withoutIsolates(view.accessibilityLabel() ?? "")

        // Assert
        #expect(lines.contains("Waiting behind a message that was not sent"))
        #expect(failure == nil)
        #expect(view.inlineFixButton == nil)
        #expect(actions.map(\.name).contains("Delete"))
        #expect(!actions.map(\.name).contains("Try Again"))
        #expect(window.actions.performed == [PerformedAction(action: .deleteUnsent, row: id)])
        #expect(label.contains("Waiting behind a message that was not sent"))
        window.close()
        await store.release()
    }

    /// Runs `window`'s frames until `done` holds, at most 500 of them. A row that never shows and asks for no frame waits
    /// until the runner's no-progress watchdog ends the run, which fails it (lint L21: the watchdog is the only hang guard).
    private static func run(_ window: TimelineWindow, until done: () -> Bool) async {
        var frames = 0
        await window.run {
            frames += 1
            return done() || frames > 500
        }
    }

    /// Expects the failure line and its two controls inside the row and its text column, in order and apart.
    private static func expectLineInside(_ view: TimelineRowView, words: RowLine, send: NSButton, delete: NSButton) {
        let column = TimelineRowMetrics.textLeading + TimelineRowMetrics.textWidth(inTableOf: view.bounds.width)
        #expect(!send.isHidden && !delete.isHidden)
        #expect(view.bounds.contains(send.frame) && view.bounds.contains(delete.frame))
        #expect(words.frame.maxX <= send.frame.minX && send.frame.maxX < delete.frame.minX)
        #expect(delete.frame.maxX <= column + 1)
        #expect(send.frame.minY >= view.bounds.height - TimelineRowMetrics.runBottom - TimelineRowMetrics.failureHeight - 4)
    }

    /// An own text message from the account whose `held` act waits, starting a run.
    private static func message(held: HeldRelation) throws -> TimelineItem {
        var header = EventHeader(
            event: try EventId("$mine"), sender: TranscriptSendingTests.me, senderLabel: .named(UserText("Noor")), authorship: .own,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        header.heldRelation = .held(held)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "text"), mentions: DocumentMentions(users: [], room: .absent), reply: .none,
            mentionsOfYou: MentionsOfYou(pills: .none, highlight: .notHighlighted))
        var row = TimelineItem(id: .item(.event(header.event)), content: .message(item))
        row.placement = RowPlacement(run: .first)
        return row
    }
}

/// An outgoing repository stand-in holding one message in its room that the queue held for want of a connection.
private struct HeldEcho: EchoSource {
    /// The room.
    let room: RoomId
    /// The message's transaction.
    let transaction = try! TransactionId("held-echo")

    /// The message, in its room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        let send = SendRoomEventCommand(room: room, transaction: transaction, eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "later"])
        return [OutgoingItem(submitted: send, phase: .queued, queue: .parked(.noConnection))]
    }
}

/// An outgoing repository stand-in holding one room act held in its room.
private struct HeldActEcho: EchoSource {
    /// The room.
    let room: RoomId
    /// The act.
    let act: HeldAct

    /// The act, in its room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        room == self.room ? [OutgoingItem(held: act, room: room)] : []
    }
}

/// An outgoing repository stand-in holding one message in its room still waiting to be sent, which nothing of it left.
private struct WaitingEcho: EchoSource {
    /// The room.
    let room: RoomId
    /// The message's transaction.
    let transaction = try! TransactionId("waiting-echo")

    /// The message, in its room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        let send = SendRoomEventCommand(room: room, transaction: transaction, eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "later"])
        return [OutgoingItem(submitted: send, phase: .queued, queue: .waiting)]
    }
}

extension ListsStore {
    /// Writes what the queue holds for a reaction to `target` that waited over an hour without a connection: its
    /// `sync.sendRoomEvent` intent parked `noConnection` before its request froze, and its outgoing row naming the target.
    @concurrent
    func holdReaction(on target: EventId, in room: RoomId, transaction: TransactionId) async throws {
        let intent = IntentID.random()
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try txn.execute(HeldReactionIntent.insert, intent.bytes, effect: .bookkeeping)
            try OutgoingRows.insert(
                NewOutgoing(
                    transaction: transaction, intent: intent, room: room, laneSequence: 1, kind: .reaction, target: .event(target), thread: .main,
                    content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": "👍"]]),
                in: &txn)
        }
    }
}

/// The raw intent row of a held reaction, as only the queue writes it: `sync.sendRoomEvent`, parked (3) `noConnection`
/// at `prepare`, before its request froze.
private enum HeldReactionIntent: StoreStatement {
    /// The row.
    case insert

    /// The intent ID, also its idempotency key.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO intent (intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, payload, attempts, last_failure,
                            park_reason, terminal_reason, created_commit, trace)
        VALUES (?1, 'sync.sendRoomEvent', ?1, NULL, NULL, 3, 'prepare', 1, x'7B7D', 0, NULL, '["noConnection"]', NULL, 1,
                x'00000000000000000000000000000001')
        """
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
