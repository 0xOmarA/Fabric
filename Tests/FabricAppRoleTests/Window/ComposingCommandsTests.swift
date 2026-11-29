import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import FabricUI
import Foundation
import Synchronization
import Testing

/// The shown composer's typing notifications reach the account (ES 1.8.6 rule 11, DC 12.1 `sync.typing`): the session
/// gives every composer it builds the account's `ComposingCommands`, whose commands the owner imports into the room's
/// typing state and its `sync.typing` intent (read back from the store, never from a mock).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposingCommandsTests {
    /// The first committed keystroke in the shown room's composer records the room's typing state as typing, through
    /// the inbox and the owner's import, and queues the room's `sync.typing` intent.
    @Test func firstKeystrokeInTheComposerRecordsTheRoomsTypingState() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.openRoom(open.rooms[0])
        guard case .room(_, _, let composer) = open.session.shown else {
            Issue.record("the room is not shown")
            return
        }
        let room = open.rooms[0]
        let account = open.account.key

        // Act
        composer.textView.insertText("h", replacementRange: NSRange(location: NSNotFound, length: 0))
        let state = try await open.scene.waitForTypingState(.typing, of: room, account: account, feed: open.session.surface.feed)
        let kinds = try await open.scene.intentKinds(of: account)
        await open.close()

        // Assert
        #expect(composer.signalSink === open.session.composing)
        #expect(state == .typing)
        #expect(kinds.contains("sync.typing"))
    }

    /// Typing in the composer of a conversation shown only as a search result's preview announces nothing (DESIGN.md
    /// 3.6.5, the rule that nothing another person sees follows from looking): the keystroke records no typing state and
    /// queues no `sync.typing`. Return on the result makes it the window's conversation, and the next keystroke there
    /// records the room as typing, so the silence before is the preview's and not a composer that sends nothing. The
    /// typing state is read once every typing command the keystroke queued went to the inbox (`recorded()`), so a notice
    /// on its way is not missed.
    @Test func typingInAPreviewedSearchResultRecordsNoTypingState() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 6 }
        search.page.model.choose(.messages)
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })
        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let previewed = open.rooms[1]
        let account = open.account.key
        let composer = try #require(controller.pane.composer)

        // Act
        await open.scene.settled { composer.textView.insertText("h", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        await open.session.composing.recorded()
        let whilePreviewed = try await open.scene.recordedTypingState(of: previewed, account: account)
        let kindsWhilePreviewed = try await open.scene.intentKinds(of: account)
        await open.scene.settled { search.page.commitChosen() }
        await open.scene.settle { !search.isOpen && open.session.shownRoom == previewed }
        let opened = try #require(controller.pane.composer)
        opened.textView.insertText("i", replacementRange: NSRange(location: NSNotFound, length: 0))
        let afterOpening = try await open.scene.waitForTypingState(.typing, of: previewed, account: account, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(whilePreviewed == nil)
        #expect(!kindsWhilePreviewed.contains("sync.typing"))
        #expect(afterOpening == .typing)
    }

    /// Return pressed right after the first keystroke sends the message and records the room's typing state as
    /// stopped: the stop follows the start although the start is less than 4 s old, so other clients stop showing the
    /// user as typing when the message arrives.
    @Test func sendRightAfterTheFirstKeystrokeRecordsTheRoomsTypingStateAsStopped() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.openRoom(open.rooms[0])
        guard case .room(_, _, let composer) = open.session.shown else {
            Issue.record("the room is not shown")
            return
        }
        let room = open.rooms[0]
        let account = open.account.key
        composer.textView.insertText("h", replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let state = try await open.scene.waitForTypingState(.stopped, of: room, account: account, feed: open.session.surface.feed)
        await open.scene.settled { await composer.sendsSettled() }
        await open.close()

        // Assert
        #expect(composer.textView.string.isEmpty)
        #expect(state == .stopped)
    }


    /// Send Read Receipts turned off while the room is announced as typing (fourth audit S-C8): the send that follows
    /// still records the room's typing state as stopped at once, instead of others seeing "typing" until the server's
    /// idle stop, and the room is no longer announced. Each wait lets a retry of the typing command run (N28L-27: on a
    /// loaded Mac the first typing state was written only by the retry, which the old waits rested before).
    @Test func turningReceiptsOffWhileTypingStopsTheTypingAfterARetry() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.openRoom(open.rooms[0])
        guard case .room(_, _, let composer) = open.session.shown else {
            Issue.record("the room is not shown")
            return
        }
        let room = open.rooms[0]
        let account = open.account.key
        composer.textView.insertText("h", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = await open.scene.typingState(reaching: .typing, of: room, account: account)
        open.session.composing.sendsTyping = { _ in false }

        // Act
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let state = await open.scene.typingState(reaching: .stopped, of: room, account: account)
        await open.scene.settled { await composer.sendsSettled() }
        let announced = open.session.composing.announcedRooms
        await open.close()

        // Assert
        #expect(typing == .typing)
        #expect(state == .stopped)
        #expect(!announced.contains(room))
    }
}

/// `ComposingCommands.recorded()` on its own (CR-W13-152): a wait for the typing hand-overs ends when its task is
/// cancelled, so a hand-over that never ends holds no caller that stopped waiting (a scene that came to rest first).
@MainActor
@Suite
struct ComposingCommandsWaitTests {
    /// A cancelled wait for the hand-overs ends while the typing command before it is still being recorded; the
    /// command goes on, is recorded once the inbox lets it through, and a later wait ends behind it.
    @Test func cancelledWaitForTheHandOversEndsWhileATypingCommandIsStillBeingRecorded() async throws {
        // Arrange
        let inbox = HeldInbox()
        let capabilities = LiveCapabilities(AccountCapabilities(access: .member, versions: .known(SupportedVersions(versions: ["v1.17"]))))
        let composing = ComposingCommands(commands: inbox, capabilities: capabilities, time: ManualTimeSource().timeSource)
        let waiters = Activity.tracked()
        composing.deliver(.typing(.typing), in: try RoomId("!typing:fabric.test"))
        await inbox.latch.untilHeld(atLeast: 1)
        let waiting: @MainActor () async -> Void = { await composing.recorded() }
        let waiter = waiters.root("test.recorded", operation: waiting)
        await waiters.quiescent()
        let parked = waiters.snapshot?.parked

        // Act
        waiter.cancel()
        await waiters.quiescent()
        let afterCancel = waiters.snapshot?.live
        inbox.latch.open()
        await waiter.value
        await composing.recorded()

        // Assert
        #expect(parked == ["test.recorded"])
        #expect(afterCancel == 0)
        #expect(inbox.kinds == [SetTypingCommand.kind])
    }
}

/// An inbox that holds each command at a latch until the test opens it, then records it.
final class HeldInbox: CommandSubmitter {
    /// Where each submit waits.
    let latch = ClockFreeLatch()
    /// The kinds of the commands recorded, in order.
    private let recorded = Mutex<[CommandKindID]>([])

    /// An inbox holding every command until `latch` opens.
    init() {}

    /// The kinds of the commands recorded so far.
    var kinds: [CommandKindID] {
        recorded.withLock { $0 }
    }

    /// Waits at the latch, then records `command`.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        await latch.pass()
        recorded.withLock { $0.append(command.kind) }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }
}

/// Reads of the typing state the owner imported.
extension AppScene {
    /// The typing state of `room` once it is `expected`, a retry of the typing command included (N28L-27): on a loaded Mac
    /// the store can refuse the command's first write, and the intent engine writes it again after its backoff
    /// (`work.intent.retryTimer`, 2 s on the scene's clock), which a rest never lets pass. The wait moves the clock to that
    /// retry, at most `retries` times; a scene that rests with neither the state nor a retry fails the wait.
    func typingState(reaching expected: OwnTyping, of room: RoomId, account: AccountKey, retries: Int = 3) async -> OwnTyping? {
        let time = time
        for _ in 0...retries {
            var state: OwnTyping?
            await settle(untilAsync: {
                state = try? await self.typingState(of: room, account: account)
                return state == expected || time.lead(ofSleeperLabelled: "work.intent.retryTimer") != nil
            })
            if state == expected {
                return state
            }
            guard let lead = time.lead(ofSleeperLabelled: "work.intent.retryTimer") else {
                return state
            }
            await time.advance(by: lead)
        }
        return try? await typingState(of: room, account: account)
    }

    /// The typing state `account`'s store holds for `room` now, without waiting.
    func typingState(of room: RoomId, account: AccountKey) async throws -> OwnTyping? {
        try await read(account) { snapshot throws(StoreFailure) in try snapshot.query(TypingStateProbe.ofRoom, room.rawValue).first?.state }
    }

    /// The typing state `account` last recorded for `room`, imported or not: the newest `sync.setTyping` command of the
    /// room still in the account's inbox, else the state the owner imported into the store. Every recorded command is in
    /// one of the two, and the owner deletes an inbox row only after importing it, so this reads what the account last
    /// asked for even when no owner ran after the command was recorded (the app quit).
    func recordedTypingState(of room: RoomId, account: AccountKey) async throws -> OwnTyping? {
        let inbox = try await InboxWriter.open(paths.account(account), profile: .host, sealing: custodian.sealingKey(for: account), modules: try .inbox)
        let pending = try await inbox.entries(limit: 10_000).compactMap { entry -> OwnTyping? in
            guard case .readable(let row) = entry, row.kind.rawValue == SetTypingCommand.kind.rawValue,
                let command = try? SetTypingCommand(json: try CommandEnvelope.decode(row.envelope).payload), command.room == room
            else {
                return nil
            }
            return command.typing
        }
        guard let newest = pending.last else {
            return try await typingState(of: room, account: account)
        }
        return newest
    }

    /// Waits through the scene until `account`'s store holds `expected` as the typing state of `room`, read now, at
    /// every commit `feed` carries and at rest (`committed(feed:_:)`): a state that never comes fails the wait once the
    /// scene rests, and a read the store refuses is rethrown at once.
    func waitForTypingState(_ expected: OwnTyping, of room: RoomId, account: AccountKey, feed: ChangeFeed) async throws -> OwnTyping? {
        let found = await committed(feed: feed) { () async -> Result<OwnTyping, any Error>? in
            do {
                let state = try await typingState(of: room, account: account)
                return state == expected ? .success(expected) : nil
            } catch {
                return .failure(error)
            }
        }
        return try found?.get()
    }
}

/// The desired typing state of a room, by room ID.
private enum TypingStateProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The state.
    typealias Row = TypingStateRow

    /// The SQL.
    var sql: StaticString {
        "SELECT t.desired FROM typing_outbox AS t JOIN room_ref AS r ON r.room_nid = t.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One typing state.
private struct TypingStateRow: Sendable, SQLRowDecodable {
    /// The state.
    let state: OwnTyping

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(OwnTyping.self, 0)
    }
}
