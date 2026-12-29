import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A test copy's stand-in person (`FABRIC_SUITE_ATTENTION`) through the production composition: the window's attention
/// publisher, the receipt gate and the account's send path run their real code on the stand-in's facts, so an
/// acceptance row can open a conversation "in front of" the copy and see the read receipt reach the server, then switch
/// the stand-in to idle and see none for what arrives next. The scene's window stays off screen, never key and never in
/// an active application: without the stand-in, nothing here would ever be receipted. Messages come in `/sync` answers
/// of the scene's in-process homeserver, which receives the receipts and answers them, and the clock is the scene's.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SuiteAttentionCompositionTests {
    /// The conversation Alice writes in.
    nonisolated static let room = "!read:fabric.test"

    /// Attended: the room opened with Alice's message on screen is receipted (`m.read`) once the message was on screen
    /// for the gate's dwell. Switched to idle: her next message, on screen for ten times the dwell, is not. Switched back
    /// to attended: it is receipted one dwell later.
    @Test func attendedOpeningReceiptsAndIdleSendsNothing() async throws {
        let standIn = SuiteAttention(.attended)
        let open = try await Self.openRoom(standIn: standIn, messages: ["first"])

        await open.scene.time.advance(by: AttentionFacts.seenDwell)
        await open.scene.settle { Self.receipts(open.scene).count == 1 }
        let attended = Self.receipts(open.scene)
        standIn.set(.idle)
        try await Self.deliver("second", from: "s0", to: "s1", open)
        await open.scene.time.advance(by: AttentionFacts.seenDwell * 10)
        _ = await open.scene.rest()
        let idle = Self.receipts(open.scene)
        standIn.set(.attended)
        await open.scene.time.advance(by: AttentionFacts.seenDwell)
        await open.scene.settle { Self.receipts(open.scene).count == 2 }
        let back = Self.receipts(open.scene)
        await open.quit()

        #expect(attended == ["m.read $first"])
        #expect(idle == ["m.read $first"])
        #expect(back == ["m.read $first", "m.read $second"])
    }

    /// The account chose private read receipts (Settings › Notifications, `LedgerPreferences.receipts`) and the room's
    /// own Send Read Receipts was never turned: reading the room sends `m.read.private`, and so does Room › Mark as Read
    /// on the message that arrived while the stand-in was idle. No public receipt reaches the server on either path,
    /// which read the choice through the store each (`StoreDestinationResolver.receiptKind`, `RoomActions.receiptKind`).
    ///
    /// Breakage (third test-strength audit, A9): the two mapping lines of either reader swapped, or the gate passing
    /// `.read`, and every other member sees how far the person has read after they turned that off.
    @Test func anAccountsPrivateChoiceSendsOnlyPrivateReceiptsWhenReadingAndMarkingRead() async throws {
        let standIn = SuiteAttention(.attended)
        let open = try await Self.openRoom(standIn: standIn, messages: ["first"])
        let window = try #require(open.composition.window)
        let session = try #require(window.session)
        try await session.surface.owner.write { txn throws(StoreFailure) in try LedgerPreferences.setReceiptVisibility(.privateReceipt, in: &txn) }

        await open.scene.time.advance(by: AttentionFacts.seenDwell)
        await open.scene.settle { Self.receipts(open.scene).count == 1 }
        let read = Self.receipts(open.scene)
        standIn.set(.idle)
        try await Self.deliver("second", from: "s0", to: "s1", open)
        await open.scene.time.advance(by: AttentionFacts.seenDwell * 10)
        _ = await open.scene.rest()
        let idle = Self.receipts(open.scene)
        #expect(window.shownReadState == .unread)
        window.perform(.markAsRead)
        await open.scene.settle { Self.receipts(open.scene).count == 2 }
        let marked = Self.receipts(open.scene)
        await open.quit()

        #expect(read == ["m.read.private $first"])
        #expect(idle == ["m.read.private $first"])
        #expect(marked == ["m.read.private $first", "m.read.private $second"])
    }

    /// Idle from launch: the room opened with Alice's message on screen gets no receipt however long it stays; once the
    /// stand-in attends, the message is receipted one dwell later.
    @Test func idleOpeningSendsNothingUntilTheStandInAttends() async throws {
        let standIn = SuiteAttention(.idle)
        let open = try await Self.openRoom(standIn: standIn, messages: ["first"])

        await open.scene.time.advance(by: AttentionFacts.seenDwell * 10)
        _ = await open.scene.rest()
        let idle = Self.receipts(open.scene)
        standIn.set(.attended)
        await open.scene.time.advance(by: AttentionFacts.seenDwell)
        await open.scene.settle { !Self.receipts(open.scene).isEmpty }
        let attended = Self.receipts(open.scene)
        await open.quit()

        #expect(idle == [])
        #expect(attended == ["m.read $first"])
    }

    @Test func aMessageArrivingUnderMarkAsUnreadCannotTurnItIntoAReadReceipt() async throws {
        // An already-read conversation, independent of any pending receipt
        // from this window or the first sync of an empty timeline.
        let open = try await Self.openRoom(standIn: SuiteAttention(.idle), messages: ["first"], receipt: EventId("$first"))
        let window = try #require(open.composition.window)
        await open.scene.settle { window.shownReadState == .read }
        let menu = try #require(window.headerMenu())
        let item = try #require(menu.items.first { $0.action == FabricMenuAction.toggleRead.selector })
        let session = try #require(window.session)
        let room = try #require(session.shownRoom)
        try #require(item.representedObject as? MenuCommand == .setRead(account: session.surface.key, room: room, read: false))
        try await Self.deliver("second", from: "s0", to: "s1", open)
        await open.scene.settle { window.shownReadState == .unread }
        window.router.perform(.toggleRead, sender: item)
        _ = await open.scene.rest()
        let receipts = Self.receipts(open.scene)
        await open.quit()
        #expect(receipts.isEmpty)
    }

    /// The receipts the server received, as `<type> <event>`, in arrival order.
    static func receipts(_ scene: AppScene) -> [String] {
        scene.server.exchanges.filter { $0.request.method == .post && $0.request.path.contains("/receipt/") }.map { exchange in
            let parts = exchange.request.path.split(separator: "/").suffix(2).map { String($0).removingPercentEncoding ?? String($0) }
            return parts.joined(separator: " ")
        }
    }

    /// A scene reading attention through `standIn`, signed in, with the room joined by its first `/sync` holding Alice's
    /// `messages`, the room open in the window with her messages shown. The server answers every receipt and read marker.
    static func openRoom(standIn: SuiteAttention, messages: [String], receipt: EventId? = nil) async throws -> StandInRoom {
        let scene = try AppScene(wire: .homeserver, attention: .standIn(standIn))
        _ = try await scene.signIn()
        let empty = ServerResponse.ok(try JSONDocument.parse(Array("{}".utf8)).root.decode(JSONValue.self))
        scene.server.answerAlways(RequestPattern(.post, pathPrefix: "/_matrix/client/v3/rooms/"), with: .response(empty))
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s0", room: room, messages: messages, joining: true, receipt: receipt)))
        await scene.settle { scene.syncParked(from: "s0") }
        let window = try #require(composition.window)
        let session = try #require(window.session)
        let roomId = try RoomId(room)
        await scene.settled { session.open(roomId, origin: .keyboard) }
        await scene.settle { window.timeline.displayed.count >= messages.count }
        return StandInRoom(scene: scene, composition: composition, run: run)
    }

    /// Answers the `/sync` from `since` with Alice's `message`, moving to `next`, and waits until the window shows it.
    static func deliver(_ message: String, from since: String, to next: String, _ open: StandInRoom) async throws {
        #expect(open.scene.answerSync(from: since, with: try AppScene.syncResponse(next: next, room: room, messages: [message], joining: false)))
        let event = try EventId("$" + message)
        let window = try #require(open.composition.window)
        await open.scene.settle { open.scene.syncParked(from: next) && window.timeline.displayed.contains { $0.id == .item(.event(event)) } }
    }
}

/// A running scene with the room open.
struct StandInRoom {
    let scene: AppScene
    let composition: AppComposition
    let run: Task<AppRunEnd, Never>

    func quit() async {
        _ = await scene.quit(composition, run: run)
    }
}
