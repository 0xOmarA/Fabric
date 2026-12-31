import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPlatform
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A61: with no conversation open and conversations unread, the empty pane is no dead end. It says how many
/// conversations have unread messages and offers View Unreads, which shows them without opening a conversation, so
/// nothing is marked read or receipted by itself. Through the production composition with a stand-in person who attends
/// the window, so a conversation that opened would be receipted after the gate's dwell, as in the app.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EmptyPaneUnreadsWindowTests {
    /// The two conversations Alice wrote in, each with one message the account has not read.
    nonisolated static let rooms = ["!waiting-a:fabric.test", "!waiting-b:fabric.test"]

    @Test func arrivingShortcutsLeaveTheAccountActionUnderThePointer() async throws {
        let open = try await Self.launch()
        let window = try #require(open.composition.window)
        let session = try #require(window.session)
        await open.scene.settle { (window.pane.tabContent?.view as? CatchUpView)?.conversations.count == 2 }
        let pane = CatchUpView()
        pane.frame.size = CGSize(width: 750, height: 720)
        pane.show(count: 1, items: [], scope: .account, locale: .current, avatars: session.avatars)
        pane.layoutSubtreeIfNeeded()
        let button = pane.browse.frame
        pane.show(count: 3, items: session.list.displayed, scope: .account, locale: .current, avatars: session.avatars)
        pane.layoutSubtreeIfNeeded()
        #expect(pane.browse.frame == button)
        #expect(pane.conversations.count == 2)
        #expect(pane.conversations.allSatisfy { !$0.isHidden && !$0.frame.intersects(button) })
        await open.quit()
    }

    @Test func aConversationOpensOnlyFromTheCurrentChoice() async throws {
        let open = try await Self.launch()
        let window = try #require(open.composition.window)
        let session = try #require(window.session)
        await open.scene.settle { (window.pane.tabContent?.view as? CatchUpView)?.conversations.count == 2 }
        let start = try #require(window.pane.tabContent?.view as? CatchUpView)
        let first = try #require(start.conversations.first)
        start.browse.performClick(nil)
        await open.scene.settle { window.unreadsList?.entries.isEmpty == false }
        first.performClick(nil)
        _ = await open.scene.rest()
        #expect(session.shownRoom == nil)
        window.router.perform(.showAllUnreads, sender: nil)
        let home = try #require(window.pane.tabContent?.view as? CatchUpView)
        let second = try #require(home.conversations.first { $0.accessibilityLabel()?.contains("Waiting room 1") == true })
        second.performClick(nil)
        await open.scene.settle { session.shownRoom != nil }
        #expect(session.shownRoom?.rawValue == Self.rooms[1])
        await open.quit()
    }

    /// Fails if the empty pane offers no way to the unread messages, counts them wrongly, or if showing them opens a
    /// conversation or sends a receipt or read marker.
    @Test func theEmptyPaneCountsTheUnreadConversationsAndViewUnreadsOpensNone() async throws {
        let open = try await Self.launch()
        let window = try #require(open.composition.window)
        let session = try #require(window.session)
        let ids = try Self.rooms.map(RoomId.init)
        await open.scene.settle {
            ids.allSatisfy { room in session.list.displayed.contains { $0.id == room && $0.badge != .none && $0.badge != .notCounted } }
        }
        await open.scene.settle { window.pane.tabContent?.view is CatchUpView }
        let card = try #require(window.pane.tabContent?.view as? CatchUpView)
        let body = card.summary.stringValue
        let choices = card.conversations.compactMap { $0.accessibilityLabel() }

        card.browse.performClick(nil)
        await open.scene.settle { window.unreadsList?.entries.isEmpty == false }
        let list = try #require(window.unreadsList)
        let host = try #require(window.window)
        #expect(window.pane.tabContent === list && host.firstResponder === list.table)
        let index = try #require(list.entries.lastIndex { if case .message = $0 { true } else { false } })
        list.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        await open.scene.time.advance(by: AttentionFacts.seenDwell * 3)
        _ = await open.scene.rest()
        let shown = session.shownRoom
        let showsUnreads = session.listView.showsUnreads
        let sent = open.scene.server.exchanges.map(\.request).filter {
            $0.method == .post && ($0.path.contains("/receipt/") || $0.path.contains("/read_markers"))
        }.map(\.path)
        list.table.keyDown(with: try ComposerFocusRealWindowTests.key("\u{1b}", host, code: 53))
        await open.scene.settle { !session.listView.showsUnreads }
        let returned = try #require(window.pane.tabContent?.view as? CatchUpView)
        let restored = returned.conversations.compactMap { $0.accessibilityLabel() }
        returned.browse.performClick(nil)
        await open.scene.settle { window.unreadsList?.entries.isEmpty == false }
        let chooser = try #require(window.unreadsList)
        chooser.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        chooser.table.keyDown(with: try ComposerFocusRealWindowTests.key("\r", host, code: 36))
        await open.scene.settle { session.shownRoom != nil }
        let opened = session.shownRoom
        #expect(window.unreadsList === chooser && session.sidebar.replacement === chooser)
        await open.quit()

        #expect(body == L10n.emptyPaneUnreadMany(count: 2))
        #expect(choices.count == 2 && !choices.contains { $0.contains("waiting in room") })
        #expect(showsUnreads)
        #expect(shown == nil)
        #expect(sent == [], "\(sent)")
        #expect(restored == choices)
        #expect(opened == ids.last)
    }

    /// A scene whose stand-in person attends the window, signed in, joined by its first `/sync` to the two rooms with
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
            let tag = "w\(index)"
            let state = [
                stateEvent("$\(tag)-create", type: "m.room.create", key: "", sender: alice, content: #"{"room_version":"11"}"#),
                stateEvent("$\(tag)-name", type: "m.room.name", key: "", sender: alice, content: #"{"name":"Waiting room \#(index)"}"#),
                stateEvent("$\(tag)-alice", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
                stateEvent("$\(tag)-me", type: "m.room.member", key: own, sender: own, content: #"{"membership":"join"}"#),
            ]
            let message =
                #"{"event_id":"$\#(tag)-unread","type":"m.room.message","sender":"\#(alice)","origin_server_ts":\#(1_700_000_001_000 + index),"content":{"msgtype":"m.text","body":"waiting in room \#(index)"}}"#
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
