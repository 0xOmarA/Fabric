import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The image-pack read model over a real store (`image_packs.md`, `m.room.image_pack.yaml`): what a pack offers, the
/// defining room's name and avatar where a pack states none, the canonical spaces whose packs a room surfaces, and the
/// account's references listed whether or not they resolve.
@Suite(.scratchDirectory)
struct ImagePackReadModelTests {
    /// The room the packs are read for.
    static let room = AdminHarness.room

    /// A pack with `"usage": []` offers emoticons and stickers alike ("If absent or empty, all usage types are
    /// assumed"), so the read model offers it in both pickers, while a sticker-only pack offers no emoticons.
    @Test func emptyUsageOffersEmoticonsAndStickers() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(
            Self.room,
            extra: [
                try Self.state("m.room.image_pack", #"{"pack":{"display_name":"All","usage":[]},"images":{"a":{"url":"mxc:@x/a"}}}"#, key: "all"),
                try Self.state("m.room.image_pack", #"{"pack":{"display_name":"S","usage":["sticker"]},"images":{"s":{"url":"mxc:@x/s"}}}"#, key: "s"),
            ])

        // Act
        let packs = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.available(in: Self.room, in: snapshot) }.packs

        // Assert
        #expect(packs.map(\.id.stateKey) == ["all", "s"])
        #expect(packs.map { [$0.offers(.emoticon), $0.offers(.sticker)] } == [[true, true], [false, true]])
    }

    /// A pack without `pack`, and one whose `pack` names neither a display name nor an avatar, take the defining room's
    /// `m.room.name` and `m.room.avatar`; a pack that states both keeps its own.
    @Test func packWithoutMetadataTakesRoomNameAndAvatar() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(
            Self.room,
            extra: [
                try Self.state("m.room.name", #"{"name":"Party Room"}"#),
                try Self.state("m.room.avatar", #"{"url":"mxc:@x/room"}"#),
                try Self.state("m.room.image_pack", #"{"images":{"a":{"url":"mxc:@x/a"}}}"#, key: "bare"),
                try Self.state("m.room.image_pack", #"{"pack":{"attribution":"Bob"},"images":{"b":{"url":"mxc:@x/b"}}}"#, key: "partial"),
                try Self.state("m.room.image_pack", #"{"pack":{"display_name":"Own","avatar_url":"mxc:@x/own"},"images":{}}"#, key: "own"),
            ])

        // Act
        let packs = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.available(in: Self.room, in: snapshot) }.packs

        // Assert
        #expect(packs.map(\.id.stateKey) == ["bare", "own", "partial"])
        #expect(packs.map(\.name) == [.room(.named(UserText("Party Room"))), .declared(UserText("Own")), .room(.named(UserText("Party Room")))])
        #expect(packs.map(\.avatar) == [try Self.uri("room"), try Self.uri("own"), try Self.uri("room")])
        #expect(packs[2].attribution == UserText("Bob"))
    }

    /// The room's canonical space and that space's canonical space both contribute their packs, nearest first.
    @Test func canonicalSpaceChainIsWalkedRecursively() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let spaceA = try RoomId("!a:example.org")
        let spaceB = try RoomId("!b:example.org")
        try await harness.join(Self.room, extra: [try Self.parent(spaceA, of: Self.room)])
        try await harness.join(spaceA, extra: [try Self.parent(spaceB, of: spaceA), try Self.pack("pa", in: spaceA)])
        try await harness.join(spaceB, extra: [try Self.pack("pb", in: spaceB)])

        // Act
        let set = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.available(in: Self.room, in: snapshot) }

        // Assert
        #expect(set.packs.map(\.id) == [ImagePackID(room: spaceA, stateKey: "pa"), ImagePackID(room: spaceB, stateKey: "pb")])
        #expect(set.packs.map(\.source) == [.space(spaceA), .space(spaceB)])
    }

    /// Two spaces naming each other as canonical parent end the walk when it comes back: each contributes once.
    @Test func canonicalSpaceCycleTerminates() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let spaceA = try RoomId("!a:example.org")
        let spaceB = try RoomId("!b:example.org")
        try await harness.join(Self.room, extra: [try Self.parent(spaceA, of: Self.room)])
        try await harness.join(spaceA, extra: [try Self.parent(spaceB, of: spaceA), try Self.pack("pa", in: spaceA)])
        try await harness.join(spaceB, extra: [try Self.parent(spaceA, of: spaceB), try Self.pack("pb", in: spaceB)])

        // Act
        let spaces = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.canonicalSpaces(of: Self.room, in: snapshot) }

        // Assert
        #expect(spaces == [spaceA, spaceB])
    }

    /// A chain of six canonical spaces is followed for `spaceDepthLimit` (5) of them; the sixth contributes nothing.
    @Test func traversalStopsAtDepthLimit() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let chain = try (1...6).map { try RoomId("!s\($0):example.org") }
        try await harness.join(Self.room, extra: [try Self.parent(chain[0], of: Self.room)])
        for (index, space) in chain.enumerated() {
            let parent = index + 1 < chain.count ? [try Self.parent(chain[index + 1], of: space)] : []
            try await harness.join(space, extra: parent + [try Self.pack("p\(index + 1)", in: space)])
        }

        // Act
        let packs = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.available(in: Self.room, in: snapshot) }.packs

        // Assert
        #expect(ImagePacks.spaceDepthLimit == 5)
        #expect(packs.map(\.id.stateKey) == ["p1", "p2", "p3", "p4", "p5"])
    }

    /// A canonical space the user has left offers none of its packs, though the store still holds them, and the walk
    /// stops there, so its own canonical space is not reached either.
    @Test func spaceUserHasNotJoinedContributesNoPacks() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let left = try RoomId("!left:example.org")
        let above = try RoomId("!above:example.org")
        try await harness.join(Self.room, extra: [try Self.parent(left, of: Self.room)])
        try await harness.join(left, extra: [try Self.parent(above, of: left), try Self.pack("gone", in: left)])
        try await harness.join(above, extra: [try Self.pack("above", in: above)])
        try await Self.leave(left, in: harness)

        // Act
        let set = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.available(in: Self.room, in: snapshot) }

        // Assert
        #expect(set.packs.isEmpty)
    }

    /// A parent that is not canonical, and a canonical parent without `via` (no longer a parent, `m.space.parent.yaml`),
    /// surface nothing; with two canonical parents, the lowest room ID is the one followed.
    @Test func nonCanonicalParentIsNotSurfaced() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let claim = try RoomId("!claim:example.org")
        let noVia = try RoomId("!novia:example.org")
        let higher = try RoomId("!z:example.org")
        let lower = try RoomId("!m:example.org")
        try await harness.join(
            Self.room,
            extra: [
                try Self.state("m.space.parent", #"{"via":["example.org"]}"#, key: claim.rawValue),
                try Self.state("m.space.parent", #"{"canonical":true}"#, key: noVia.rawValue),
                try Self.parent(higher, of: Self.room), try Self.parent(lower, of: Self.room),
            ])
        for space in [claim, noVia, higher, lower] {
            try await harness.join(space, extra: [try Self.pack("p", in: space)])
        }

        // Act
        let packs = try await harness.read { snapshot throws(StoreFailure) in try ImagePacks.available(in: Self.room, in: snapshot) }.packs

        // Assert
        #expect(packs.map(\.id) == [ImagePackID(room: lower, stateKey: "p")])
    }

    /// Every reference of `m.image_pack.rooms` is listed in the document's order: a resolved pack with its room's name, a
    /// room the store never held, a pack its room no longer defines and a room the user left are listed unresolved with
    /// their reasons, while `available` offers only the resolved one.
    @Test func referencesListUnresolvedOnesInDocumentOrder() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let party = try RoomId("!party:example.org")
        let left = try RoomId("!left:example.org")
        try await harness.join(party, extra: [try Self.pack("p", in: party)])
        try await harness.join(left, extra: [try Self.pack("l", in: left)])
        try await Self.leave(left, in: harness)
        try await harness.join(Self.room)
        try await harness.setGlobalAccountData(
            type: "m.image_pack.rooms",
            content: #"{"rooms":{"!unknown:example.org":{"u":{}},"!party:example.org":{"deleted":{},"p":{}},"!left:example.org":{"l":{}}}}"#)

        // Act
        let read = try await harness.read { snapshot throws(StoreFailure) in
            ReferenceReading(references: try ImagePackReferences.list(in: snapshot), offered: try ImagePacks.available(in: Self.room, in: snapshot).packs)
        }

        // Assert
        #expect(
            read.references.map(\.id) == [
                ImagePackID(room: try RoomId("!unknown:example.org"), stateKey: "u"), ImagePackID(room: party, stateKey: "deleted"),
                ImagePackID(room: party, stateKey: "p"), ImagePackID(room: left, stateKey: "l"),
            ])
        #expect(
            read.references.map(\.resolution.label) == ["unresolved(roomNotInStore)", "unresolved(packAbsent)", "resolved(p)", "unresolved(roomNotJoined)"])
        #expect(read.offered.map(\.id) == [ImagePackID(room: party, stateKey: "p")])
    }

    /// A state event of `room` (the test room unless given) under `key`.
    static func state(_ type: String, _ content: String, key: String = "", in room: RoomId = room) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state(type, key, content.withMxcScheme, id: "$\(type)-\(key)-\(room.rawValue)", in: room)
    }

    /// `mxc://x/<id>`.
    static func uri(_ id: String) throws -> MxcUri {
        try MxcUri("mxc://x/\(id)")
    }

    /// `child`'s canonical `m.space.parent` naming `parent`.
    static func parent(_ parent: RoomId, of child: RoomId) throws -> Decoded<TimelineEvent> {
        try state("m.space.parent", #"{"via":["example.org"],"canonical":true}"#, key: parent.rawValue, in: child)
    }

    /// A one-image pack of `room` under `key`.
    static func pack(_ key: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try state("m.room.image_pack", #"{"pack":{"display_name":"\#(key)"},"images":{"\#(key)":{"url":"mxc://x/\#(key)"}}}"#, key: key, in: room)
    }

    /// Records that the account left `room`, as a `rooms.leave` section with its own leave does; the room's state stays.
    static func leave(_ room: RoomId, in harness: AdminHarness) async throws {
        let member = try RoomEvents.state(
            "m.room.member", AdminHarness.me.rawValue, #"{"membership":"leave"}"#, id: "$leave-\(room.rawValue)", sender: AdminHarness.me.rawValue, in: room)
        let delta = try RoomEvents.delta(.leave, RoomEvents.after([member]), in: room)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: AdminHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}

/// The references and the offered packs, read in one snapshot.
struct ReferenceReading: Sendable {
    /// `ImagePackReferences.list`.
    let references: [ImagePackReference]
    /// `ImagePacks.available`'s packs.
    let offered: [ImagePack]
}

/// A resolution as a word with its reason or state key, for whole-list comparisons.
extension ImagePackResolution {
    /// `resolved(<state key>)` or `unresolved(<reason>)`.
    var label: String {
        switch self {
        case .resolved(let pack): "resolved(\(pack.id.stateKey))"
        case .unresolved(let reason): "unresolved(\(reason))"
        }
    }
}

/// Test JSON written with `mxc:@` for the `mxc://` scheme, so a test body holds no `//` that reads as a comment.
extension String {
    /// The text with every `mxc:@` spelled `mxc://`.
    var withMxcScheme: String {
        replacingOccurrences(of: "mxc:@", with: "mxc:" + "//")
    }
}
