import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Send as File on an unsent message through the production composition (DESIGN 3.12.3): the row's fix sends the text
/// as a file where the message was going and drops the message only once the file's send is recorded, so a file that
/// cannot be sent leaves the message with its fixes. The oracle is the account's outgoing items as the window reads
/// them and the prompts the scene saw.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendAsFileCompositionTests {
    /// A refused reply to alice's message sent as a file: the file is recorded answering the same message, and then the
    /// message goes.
    @Test func sendAsFileKeepsTheReplyAndDropsTheMessageOnceTheFileIsRecorded() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let (send, row) = try await Self.refusedReply(in: open)

        // Act
        open.window.pane.perform(.sendAsFile, on: row, in: TimelineKey(account: open.account.key, room: SendQueueCompositionTests.room, thread: .main))
        let gone = await SendQueueCompositionTests.settledItem(send.transaction, in: open) { _ in false }
        let file = await SendQueueCompositionTests.firstRead(of: open) { () async -> OutgoingItem? in
            try? await open.session.surface.echoes.echoes(in: SendQueueCompositionTests.room).first { $0.transaction != send.transaction }
        }
        await open.commandsSettled()
        await open.close()

        // Assert
        #expect(gone == .gone)
        #expect(ThreadComposerCompositionTests.relation(of: file) == ["m.in_reply_to": ["event_id": .string(SendQueueCompositionTests.received.rawValue)]])
        #expect(open.window.statistics.filesSent == 1)
        #expect(open.scene.prompts.informations.isEmpty)
    }

    /// A server whose upload limit is 10 bytes refuses the file before it is staged: the user is told why, and the
    /// refused message stays, still failed, so its text is not lost.
    @Test func fileThatCannotBeSentKeepsTheMessage() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.get, UploadLimitCompositionTests.configPath, status: 200, body: #"{"m.upload.size":10}"#)
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let limit = await UploadLimitCompositionTests.recordedLimit(of: open.session.surface, in: open.scene)
        let (send, row) = try await Self.refusedReply(in: open)

        // Act
        open.window.pane.perform(.sendAsFile, on: row, in: TimelineKey(account: open.account.key, room: SendQueueCompositionTests.room, thread: .main))
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        await open.commandsSettled()
        let items = try await open.session.surface.echoes.echoes(in: SendQueueCompositionTests.room)
        await open.close()

        // Assert
        #expect(limit == .bytes(10))
        #expect(items.map(\.transaction) == [send.transaction])
        #expect(items.first?.phase == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(open.scene.prompts.informations.count == 1)
        #expect(open.window.statistics.filesSent == 0)
    }

    /// Send as File happens once per message: clicked again before the first file was recorded (the inline fix, then
    /// the fix menu's item), the second click is ignored, so one file is sent and the message goes once.
    @Test func sendAsFileClickedTwiceSendsOneFile() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let (send, row) = try await Self.refusedReply(in: open)
        let key = TimelineKey(account: open.account.key, room: SendQueueCompositionTests.room, thread: .main)

        // Act
        open.window.pane.perform(.sendAsFile, on: row, in: key)
        open.window.pane.perform(.sendAsFile, on: row, in: key)
        let gone = await SendQueueCompositionTests.settledItem(send.transaction, in: open) { _ in false }
        await open.commandsSettled()
        let items = try await open.session.surface.echoes.echoes(in: SendQueueCompositionTests.room)
        await open.close()

        // Assert
        #expect(gone == .gone)
        #expect(items.filter { $0.transaction != send.transaction }.count == 1)
        #expect(open.window.statistics.filesSent == 1)
        #expect(open.window.statistics.repeatedSendsAsFile == 1)
        #expect(open.scene.prompts.informations.isEmpty)
    }

    /// A file that was sent while the message it replaces could not be dropped (the inbox refuses the drop as a full disk
    /// would) is said, so the user knows why the room shows both; the message stays with its fixes, and Send as File on
    /// it again sends no second file: it only tries to remove the message again, which is said again.
    @Test func fileSentButMessageNotDroppedIsSaidAndNotSentAgain() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let (send, row) = try await Self.refusedReply(in: open)
        let key = TimelineKey(account: open.account.key, room: SendQueueCompositionTests.room, thread: .main)
        open.window.dropReplacedMessage = { _, _, _ in throw CommandSubmitFailure.diskFull }

        // Act
        open.window.pane.perform(.sendAsFile, on: row, in: key)
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        open.window.pane.perform(.sendAsFile, on: row, in: key)
        await open.commandsSettled()
        let items = try await open.session.surface.echoes.echoes(in: SendQueueCompositionTests.room)
        await open.close()

        // Assert
        #expect(told == [AppCopy.replacedMessageNotDropped])
        #expect(items.contains { $0.transaction == send.transaction })
        #expect(items.filter { $0.transaction != send.transaction }.count == 1)
        #expect(open.window.statistics.filesSent == 1)
        #expect(open.window.statistics.repeatedSendsAsFile == 1)
        #expect(open.scene.prompts.informations == [AppCopy.replacedMessageNotDropped, AppCopy.replacedMessageNotDropped])
    }

    /// Send as File is once per message across a relaunch: the file was recorded and the message it replaces could not
    /// be removed; after the app relaunched (nothing of the first run in memory), Send as File on the leftover message
    /// sends no second file, since the file's send is in the stored state under the transaction ID made from the
    /// message's, and only removes the message.
    @Test func sendAsFileAfterARelaunchSendsNoSecondFileAndRemovesTheMessage() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let room = SendQueueCompositionTests.room
        let (send, row) = try await Self.refusedReply(in: open)
        let file = MainWindowController.fileTransaction(replacing: send.transaction)
        open.window.dropReplacedMessage = { _, _, _ in throw CommandSubmitFailure.diskFull }
        open.window.pane.perform(.sendAsFile, on: row, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.commandsSettled()
        let stored = await SendQueueCompositionTests.storedItem(file, in: open)
        let told = open.scene.prompts.informations
        await open.close()
        open.composition.window?.close()
        let milestones = RecordedMilestones()
        let relaunched = open.scene.composition(recording: milestones)
        let run = open.scene.launch(relaunched)
        await open.scene.settle { milestones.index(of: "firstFrame") != nil }
        await milestones.waitFor("runtimeStarted")
        let again = OpenWindow(scene: open.scene, composition: relaunched, run: run, account: open.account, rooms: [room])
        await again.waitUntilOwned()
        try await again.showRoomWithRows(room)
        var leftover: TimelineItem?
        await open.scene.settle {
            leftover = again.window.timeline.displayed.first {
                if case .outgoing(let echo) = $0.content, echo.transaction == send.transaction, case .failed = echo.phase { true } else { false }
            }
            return leftover != nil
        }

        // Act
        again.window.pane.perform(.sendAsFile, on: try #require(leftover), in: TimelineKey(account: open.account.key, room: room, thread: .main))
        let gone = await SendQueueCompositionTests.settledItem(send.transaction, in: again) { _ in false }
        await again.commandsSettled()
        let items = try await again.session.surface.echoes.echoes(in: room)
        await again.close()

        // Assert
        #expect(stored != nil)
        #expect(told == [AppCopy.replacedMessageNotDropped])
        #expect(gone == .gone)
        #expect(items.map(\.transaction) == [file])
        #expect(again.window.statistics.filesSent == 0)
        #expect(again.window.statistics.repeatedSendsAsFile == 1)
        #expect(open.scene.prompts.informations == told)
    }

    /// Send as File is once per message across a relaunch also when the file's outgoing row is gone and only the store's
    /// link of its transaction ID to its event (`event_txn`, DC 3.3) says it was sent: sync placed the file's event, echoed
    /// under the file's transaction ID, while the message it replaces stayed (its removal failed). After the relaunch, Send
    /// as File on the leftover message uploads and sends nothing and only removes the message.
    @Test func placedFileIsNotSentAgainAfterARelaunch() async throws {
        // Arrange
        let room = SendQueueCompositionTests.room
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let (send, row) = try await Self.refusedReply(in: open)
        let file = MainWindowController.fileTransaction(replacing: send.transaction)
        open.window.dropReplacedMessage = { _, _, _ in throw CommandSubmitFailure.diskFull }
        open.window.pane.perform(.sendAsFile, on: row, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.commandsSettled()
        let recorded = await SendQueueCompositionTests.storedItem(file, in: open)
        open.scene.transport.answer(.get, SendQueueCompositionTests.syncPath, status: 200, body: Self.placing(file))
        let placed = await SendQueueCompositionTests.settledItem(file, in: open) { _ in false }
        let told = open.scene.prompts.informations
        await open.close()
        open.composition.window?.close()
        let milestones = RecordedMilestones()
        let relaunched = open.scene.composition(recording: milestones)
        let run = open.scene.launch(relaunched)
        await open.scene.settle { milestones.index(of: "firstFrame") != nil }
        await milestones.waitFor("runtimeStarted")
        let again = OpenWindow(scene: open.scene, composition: relaunched, run: run, account: open.account, rooms: [room])
        await again.waitUntilOwned()
        await again.openRoom(room)
        var leftover: TimelineItem?
        await open.scene.settle {
            leftover = again.window.timeline.displayed.first {
                if case .outgoing(let echo) = $0.content, echo.transaction == send.transaction, case .failed = echo.phase { true } else { false }
            }
            return leftover != nil
        }

        // Act
        again.window.pane.perform(.sendAsFile, on: try #require(leftover), in: TimelineKey(account: open.account.key, room: room, thread: .main))
        let gone = await SendQueueCompositionTests.settledItem(send.transaction, in: again) { _ in false }
        await again.commandsSettled()
        let items = try await again.session.surface.echoes.echoes(in: room)
        let transport = open.scene.transport
        let requests = (transport.count(.put, SendQueueCompositionTests.sendPrefix + file.rawValue), transport.count(.post, UploadLimitCompositionTests.createPath))
        await again.close()

        // Assert
        #expect(recorded != nil)
        #expect(placed == .gone)
        #expect(told == [AppCopy.replacedMessageNotDropped])
        #expect(gone == .gone)
        #expect(items.isEmpty)
        #expect(requests.0 == 0)
        #expect(requests.1 == 0)
        #expect(again.window.statistics.filesSent == 0)
        #expect(again.window.statistics.repeatedSendsAsFile == 1)
        #expect(open.scene.prompts.informations == told)
    }

    /// A sync batch that places the file sent under `transaction` in the room as the account's own event, echoed under
    /// that transaction ID.
    static func placing(_ transaction: TransactionId) -> String {
        #"{"next_batch":"placed","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$file:fabric.test","type":"m.room.message","sender":"@me:fabric.test","origin_server_ts":1700000300000,"content":{"msgtype":"m.file","body":"message.txt","url":"mxc://fabric.test/upload1"},"unsigned":{"transaction_id":"\#(transaction.rawValue)"}}]}}}}}"#
    }

    /// Send as File on a message of an account the window no longer shows (the window switched accounts while the row
    /// was open) sends nothing and says why, rather than doing nothing; the message stays with its fixes.
    @Test func sendAsFileForAnAccountNotShownIsRefusedAndSaid() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch { transport in
            transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        }
        let (send, row) = try await Self.refusedReply(in: open)
        let elsewhere = TimelineKey(account: try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"), room: SendQueueCompositionTests.room, thread: .main)

        // Act
        open.window.pane.perform(.sendAsFile, on: row, in: elsewhere)
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        let items = try await open.session.surface.echoes.echoes(in: SendQueueCompositionTests.room)
        await open.close()

        // Assert
        #expect(told == [AppCopy.sendAsFileAccountNotShown])
        #expect(items.map(\.transaction) == [send.transaction])
        #expect(open.window.statistics.filesSent == 0)
        #expect(open.window.statistics.sendsAsFileWithoutAccount == 1)
    }

    /// Submits a reply to alice's message that the server refuses, opens the room and returns the send and its row once
    /// the row shows it failed.
    static func refusedReply(in open: OpenWindow) async throws -> (SendRoomEventCommand, TimelineItem) {
        let target = SendQueueCompositionTests.received
        let send = SendRoomEventCommand(
            room: SendQueueCompositionTests.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: ["msgtype": "m.text", "body": "too long to send as text", "m.relates_to": ["m.in_reply_to": ["event_id": .string(target.rawValue)]]],
            target: .event(target))
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        var row: TimelineItem?
        await open.scene.settle {
            row = open.window.timeline.displayed.first {
                if case .outgoing(let echo) = $0.content, echo.transaction == send.transaction, case .failed = echo.phase { true } else { false }
            }
            return row != nil
        }
        return (send, try #require(row))
    }
}

