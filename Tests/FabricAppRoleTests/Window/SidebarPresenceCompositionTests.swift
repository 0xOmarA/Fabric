import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The people's presence on the sidebar's direct conversation rows, fed through the production composition (C29, C34;
/// Slack's DM rows): the window's account session hands the list the presence the account's relay holds, and each
/// presence report the sync engine records redraws the rows, with no change to the store; a guest receives no presence
/// (owner decision 13), so its rows show none. The presence comes in `/sync` from the scene's in-process homeserver,
/// as a server with presence on sends it.
@MainActor
@Suite(.scratchDirectory)
struct SidebarPresenceCompositionTests {
    /// The direct conversation with Alice.
    nonisolated static let direct = "!dm:fabric.test"

    @Test func peopleCardsFollowPresenceWhileTheSameResultsStayOnScreen() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try Self.response(next: "s1", presence: "online", joining: true)))
        await scene.settle { scene.syncParked(from: "s1") }

        // Act
        window.presentDirectory(tab: .people)
        let directory = try #require(window.directoryPage)
        func alice() -> NSView? {
            directory.people.scroll.documentView?.subviews.first { $0.accessibilityLabel() == "Alice" }
        }
        await scene.settle { alice()?.accessibilityValue() as? String == DetailsPresence.online.shortText }
        let card = try #require(alice())
        let online = card.accessibilityValue() as? String
        #expect(scene.answerSync(from: "s1", with: try Self.response(next: "s2", presence: "unavailable", joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && card.accessibilityValue() as? String == DetailsPresence.away.shortText }
        let away = card.accessibilityValue() as? String
        #expect(scene.answerSync(from: "s2", with: try Self.response(next: "s3", presence: "offline", joining: false)))
        await scene.settle { scene.syncParked(from: "s3") && card.accessibilityValue() as? String == L10n.profileMenuOffline() }
        let offline = card.accessibilityValue() as? String
        let kept = alice() === card
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(online == DetailsPresence.online.shortText)
        #expect(away == DetailsPresence.away.shortText)
        #expect(offline == L10n.profileMenuOffline())
        #expect(kept)
    }

    /// Alice's row shows her presence as each sync reports it: a filled dot while she is online, Slack's ring once she
    /// goes offline (a report that changes nothing in the store, so only the relay's change redraws the row).
    @Test func directRowFollowsThePresenceTheSyncReports() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let list = try #require(composition.window?.session?.list)
        let room = try RoomId(Self.direct)
        await scene.settle { scene.syncParked(from: nil) }

        // Act
        #expect(scene.answerSync(from: nil, with: try Self.response(next: "s1", presence: "online", joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && Self.mark(of: room, in: list) == .presence(.online) }
        let online = Self.mark(of: room, in: list)
        #expect(scene.answerSync(from: "s1", with: try Self.response(next: "s2", presence: "offline", joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && Self.mark(of: room, in: list) == .presence(.away) }
        let offline = Self.mark(of: room, in: list)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(online == .presence(.online))
        #expect(offline == .presence(.away))
    }

    /// A guest's rows show no presence, even when its sync carries some.
    @Test func guestRowsShowNoPresence() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn(access: .guest)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let session = try #require(composition.window?.session)
        let list = session.list
        let room = try RoomId(Self.direct)
        await scene.settle { scene.syncParked(from: nil) }

        // Act
        #expect(scene.answerSync(from: nil, with: try Self.response(next: "s1", presence: "online", joining: true)))
        await scene.settle {
            scene.syncParked(from: "s1") && Self.row(of: room, in: list) != nil && session.surface.ephemeral.snapshot().presence[AppScene.alice]?.state == "online"
        }
        let mark = Self.mark(of: room, in: list)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(mark == AvatarMark.none)
    }

    /// The row of `room` while the table shows it.
    static func row(of room: RoomId, in list: RoomListViewController) -> RoomListRowView? {
        guard let index = list.row(of: room) else {
            return nil
        }
        return list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView
    }

    /// The mark on `room`'s row avatar, nil while the row is not shown.
    static func mark(of room: RoomId, in list: RoomListViewController) -> AvatarMark? {
        row(of: room, in: list)?.avatarMark
    }

    /// A `/sync` response moving to `next` that reports Alice's `presence`; when `joining`, it also joins the account to
    /// the direct conversation with her (its create event and both members) and lists it in `m.direct`.
    nonisolated static func response(next: String, presence: String, joining: Bool) throws -> ServerResponse {
        let alice = AppScene.alice.rawValue
        let own = AppScene.me.rawValue
        let state = [
            #"{"event_id":"$create","type":"m.room.create","state_key":"","sender":"\#(alice)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
            #"{"event_id":"$alice-join","type":"m.room.member","state_key":"\#(alice)","sender":"\#(alice)","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"Alice"}}"#,
            #"{"event_id":"$me-join","type":"m.room.member","state_key":"\#(own)","sender":"\#(own)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
        ]
        let rooms =
            joining
            ? #","rooms":{"join":{"\#(direct)":{"summary":{"m.joined_member_count":2,"m.invited_member_count":0},"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[],"limited":false,"prev_batch":"p-\#(next)"}}}}"#
            : ""
        let accountData = joining ? #","account_data":{"events":[{"type":"m.direct","content":{"\#(alice)":["\#(direct)"]}}]}"# : ""
        let presenceEvents = #""presence":{"events":[{"type":"m.presence","sender":"\#(alice)","content":{"presence":"\#(presence)","last_active_ago":1000}}]}"#
        let text = #"{"next_batch":"\#(next)",\#(presenceEvents)\#(accountData)\#(rooms)}"#
        return .ok(try JSONDocument.parse(Array(text.utf8)).root.decode(JSONValue.self))
    }
}
