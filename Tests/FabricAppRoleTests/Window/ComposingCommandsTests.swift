import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import FabricUI
import Foundation
import Testing

/// The shown composer's typing notifications reach the account (ES 1.8.6 rule 11, DC 12.1 `sync.typing`): the session
/// gives every composer it builds the account's `ComposingCommands`, whose commands the owner imports into the room's
/// typing state and its `sync.typing` intent (read back from the store, never from a mock).
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct ComposingCommandsTests {
    /// The first committed keystroke in the shown room's composer records the room's typing state as typing, through
    /// the inbox and the owner's import, and queues the room's `sync.typing` intent.
    @Test func firstKeystrokeInTheComposerRecordsTheRoomsTypingState() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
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

    /// Return pressed right after the first keystroke sends the message and records the room's typing state as
    /// stopped: the stop follows the start although the start is less than 4 s old, so other clients stop showing the
    /// user as typing when the message arrives.
    @Test func sendRightAfterTheFirstKeystrokeRecordsTheRoomsTypingStateAsStopped() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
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
        await composer.sendsSettled()
        await open.close()

        // Assert
        #expect(composer.textView.string.isEmpty)
        #expect(state == .stopped)
    }
}

/// Reads of the typing state the owner imported.
extension AppScene {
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

    /// Waits until `account`'s store holds `expected` as the typing state of `room`, reading again at every commit
    /// `feed` carries; the suite's time limit bounds the wait.
    func waitForTypingState(_ expected: OwnTyping, of room: RoomId, account: AccountKey, feed: ChangeFeed) async throws -> OwnTyping? {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            let state = try await read(account) { snapshot throws(StoreFailure) in try snapshot.query(TypingStateProbe.ofRoom, room.rawValue).first?.state }
            if state == expected {
                return state
            }
            guard await wakeups.next() != nil else {
                return nil
            }
            _ = subscription.drain()
        }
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
