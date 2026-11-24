import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A direct message whose other person left, in the production window (lead, 2026-11-24; the owner's sidebar and header
/// read "Empty room (was @person:server)" while the messages inside named that person): the sidebar row, the header and
/// the window title all read "Empty room (was Alice)", by the name of her last membership, and the row and the header keep
/// her picture.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EmptyConversationTitleTests {
    /// The direct message with Alice.
    static let room = try! RoomId("!dm:fabric.test")
    /// The title every surface shows: her name isolated from the sentence around it, as every name in a sentence is.
    static let title = "Empty room (was \u{2068}Alice\u{2069})"

    /// Alice joined with her name and picture and then left with a leave that names nobody: the row's title (which the
    /// row draws), the header's name and the window's title are the one title, never her ID, and the row and the header
    /// show her photo.
    @Test func aDirectMessageWhosePersonLeftIsTitledByHerName() async throws {
        // Arrange
        let picture = try MxcUri("mxc://fabric.test/alice")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join([SceneRoom(room: Self.room, name: "")], in: account.key)
            try await scene.name(AppScene.alice, "Alice", avatar: picture.rawValue, in: Self.room, of: account.key)
            try await scene.depart(AppScene.alice, from: Self.room, in: account.key)
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!dm:fabric.test"]}"#, in: account.key)
        }
        let locale = Locale(identifier: "en_US_POSIX")
        await open.scene.settle { open.session.list.displayed.contains { $0.id == Self.room } }

        // Act
        let item = try #require(open.session.list.displayed.first { $0.id == Self.room })
        let avatars = CountingAvatars()
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        row.configure(item, density: .compact, locale: locale, time: "", avatars: avatars)
        try await open.showHeader(of: Self.room)
        let header = try #require(open.window.header.content)
        let windowTitle = open.window.window?.title ?? ""
        await open.close()

        // Assert
        #expect(RoomListText.title(item.title, locale: locale) == Self.title)
        #expect(item.directPeer == AppScene.alice)
        #expect(item.personAvatar == picture)
        #expect(avatars.asked.contains(picture), "the row draws her photo: \(avatars.asked)")
        #expect(header.name == Self.title)
        guard case .person = header.kind else {
            Issue.record("the header is not drawn as Alice: \(header.kind)")
            return
        }
        #expect(windowTitle.hasPrefix(Self.title), "\(windowTitle)")
    }
}

extension AppScene {
    /// Ends `user`'s membership of the joined `room` with a leave that carries no name, as a sync's `join` section's state
    /// does when they leave.
    func depart(_ user: UserId, from room: RoomId, in account: AccountKey) async throws {
        let leave = try Self.event(
            #"{"event_id":"$dm-departed","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000500000,"content":{"membership":"leave"}}"#,
            in: room)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [leave]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        try await writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}
