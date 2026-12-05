import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricPlatform
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// ↓ and ↑ in the sidebar move its highlight only (the owner's rule: nothing another person can see happens because
/// the user looked or moved a highlight; Slack moves a highlight and opens on Return). Through the production
/// composition with a stand-in person who attends the window, so a conversation that opens is receipted after the
/// gate's dwell exactly as in the app; the scene's homeserver records every receipt and read marker.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarArrowsReadNothingTests {
    /// The three conversations Alice wrote in, each with one message the account has not read.
    nonisolated static let rooms = ["!arrow-a:fabric.test", "!arrow-b:fabric.test", "!arrow-c:fabric.test"]

    /// Down from the Rooms header across three unread conversations, each held for twice the receipt gate's dwell: no
    /// conversation opens, no receipt or read marker reaches the server and every conversation still counts unread.
    /// Return then opens the last one, under the highlight (one more Down would reach Rooms' Add row). Fails if an arrow
    /// opens what it passes (each would be receipted and lose its count), or if Return no longer opens.
    @Test func arrowsAcrossUnreadConversationsSendNothingAndReturnOpens() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = try #require(open.composition.window)
        let session = try #require(window.session)
        let ids = try Self.rooms.map(RoomId.init)
        await open.scene.settle { ids.allSatisfy { Self.counted(session, $0) } }
        let table = session.list.table
        window.window?.makeFirstResponder(table)

        // Act
        for _ in 0..<4 {
            table.keyDown(with: try Self.key(NSDownArrowFunctionKey, code: 125))
            await open.scene.time.advance(by: AttentionFacts.seenDwell * 2)
            _ = await open.scene.rest()
        }
        let shownWhileMoving = session.shownRoom
        let sentWhileMoving = Self.readRequests(open.scene)
        let countedWhileMoving = ids.filter { Self.counted(session, $0) }
        table.keyDown(with: try Self.key(0x0D, code: 36))
        await open.scene.settle { session.shownRoom != nil }
        let opened = session.shownRoom
        await open.quit()

        // Assert
        #expect(shownWhileMoving == nil)
        #expect(sentWhileMoving == [], "\(sentWhileMoving)")
        #expect(countedWhileMoving == ids)
        #expect(opened.map(ids.contains) == true)
    }

    /// Whether the list counts `room` unread.
    static func counted(_ session: AccountSession, _ room: RoomId) -> Bool {
        switch session.list.displayed.first(where: { $0.id == room })?.badge {
        case .highlight?, .notify?, .quiet?: true
        default: false
        }
    }

    /// The receipts and read markers the server received, as their paths.
    static func readRequests(_ scene: AppScene) -> [String] {
        scene.serverRequests.map(\.request).filter { $0.method == .post && ($0.path.contains("/receipt/") || $0.path.contains("/read_markers")) }
            .map(\.path)
    }

    /// A key-down of `character` with `code`, no modifier, as the keyboard sends it.
    static func key(_ character: Int, code: UInt16) throws -> NSEvent {
        let text = String(Character(try #require(Unicode.Scalar(character))))
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    /// A scene whose stand-in person attends the window, signed in, joined by its first `/sync` to the three rooms with
    /// one message from Alice each, no conversation open. The server answers every receipt and read marker.
    static func launch() async throws -> StandInRoom {
        let scene = try AppScene(wire: .homeserver, attention: .standIn(SuiteAttention(.attended)))
        _ = try await scene.signIn()
        let empty = ServerResponse.ok(try JSONDocument.parse(Array("{}".utf8)).root.decode(JSONValue.self))
        scene.server.answerAlways(RequestPattern(.post, pathPrefix: "/_matrix/client/v3/rooms/"), with: .response(empty))
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try syncResponse()))
        await scene.settle { scene.syncParked(from: "s0") }
        return StandInRoom(scene: scene, composition: composition, run: run)
    }

    /// The first `/sync`: the account and Alice joined to each room, Alice's one message in each, ids distinct per room.
    nonisolated static func syncResponse() throws -> ServerResponse {
        let alice = AppScene.alice.rawValue
        let own = AppScene.me.rawValue
        let joined = rooms.enumerated().map { index, room in
            let tag = "r\(index)"
            let state = [
                stateEvent("$\(tag)-create", type: "m.room.create", key: "", sender: alice, content: #"{"room_version":"11"}"#),
                stateEvent("$\(tag)-power", type: "m.room.power_levels", key: "", sender: alice, content: #"{"users":{"\#(alice)":100}}"#),
                stateEvent("$\(tag)-name", type: "m.room.name", key: "", sender: alice, content: #"{"name":"Arrow room \#(index)"}"#),
                stateEvent("$\(tag)-alice", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
                stateEvent("$\(tag)-me", type: "m.room.member", key: own, sender: own, content: #"{"membership":"join"}"#),
            ]
            let message =
                #"{"event_id":"$\#(tag)-unread","type":"m.room.message","sender":"\#(alice)","origin_server_ts":\#(1_700_000_001_000 + index),"content":{"msgtype":"m.text","body":"unread in room \#(index)"}}"#
            return #""\#(room)":{"summary":{"m.joined_member_count":2,"m.invited_member_count":0},"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(message)],"limited":false,"prev_batch":"p-\#(tag)"}}"#
        }
        let text = #"{"next_batch":"s0","rooms":{"join":{\#(joined.joined(separator: ","))}}}"#
        return .ok(try JSONDocument.parse(Array(text.utf8)).root.decode(JSONValue.self))
    }

    /// A state event at a fixed server time.
    nonisolated static func stateEvent(_ id: String, type: String, key: String, sender: String, content: String) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1700000000000,"content":\#(content)}"#
    }
}
