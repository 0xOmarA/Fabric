import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Incoming stickers (`stickers.md` 17 to 25): an `m.sticker` received in the timeline becomes a sticker media row
/// carrying its image source and declared size, also when it arrives encrypted (its `file`), and a sticker without a
/// usable source stays visible with its body.
@MainActor
@Suite(.scratchDirectory)
struct StickerRowTests {
    /// The room.
    static let room = try! RoomId("!stickers:example.org")

    /// A synced `m.sticker` with `url` and `info` is a sticker row with that mxc source and the declared size.
    @Test func incomingStickerBecomesAStickerMediaRow() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage(
                "$sticker", in: Self.room, from: PresentationStore.alice, type: "m.sticker", extra: "",
                content: Hoisted.literal1, at: 1_700_000_100_000)
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let sticker = timeline.content(of: "$sticker")?.mediaItem
        await store.release()

        // Assert
        #expect(sticker?.kind == .sticker)
        #expect(sticker?.media.source == .plain(try MxcUri("mxc://example.org/cat")))
        #expect(sticker?.media.info?.size == .valid(try PixelSize(width: 128, height: 96)))
        #expect(sticker?.body == UserText("waving cat"))
    }

    /// A sticker without `url` or `file` still shows as a sticker row with its body, not as an unsupported event.
    @Test func stickerWithoutUrlOrFileStaysVisibleWithItsBody() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$sticker", in: Self.room, from: PresentationStore.alice, type: "m.sticker", extra: "", content: #"{"body":"waving cat"}"#, at: 1_700_000_100_000)
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let sticker = timeline.content(of: "$sticker")?.mediaItem
        await store.release()

        // Assert
        #expect(sticker?.kind == .sticker)
        #expect(sticker?.media.source == nil)
        #expect(sticker?.body == UserText("waving cat"))
    }

    /// An encrypted `m.sticker` decrypts to a sticker row whose source is its encrypted `file`.
    @Test func encryptedStickerDecryptsToAStickerRow() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let file = Hoisted.literal2
        let sticker = try PresentationCrypto.encrypted(
            "$sticker", in: Self.room, from: PresentationStore.alice, type: "m.sticker",
            content: #"{"body":"secret cat","file":\#(file),"info":{"w":64,"h":64,"mimetype":"image/png"}}"#, session: &session, at: 1_700_000_100_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([sticker])
        try await crypto.decrypt([sticker], in: Self.room)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let row = timeline.content(of: "$sticker")?.mediaItem
        await store.release()

        // Assert
        #expect(row?.kind == .sticker)
        guard case .encrypted(let encrypted)? = row?.media.source else {
            Issue.record("the decrypted sticker has no encrypted source: \(String(describing: row))")
            return
        }
        #expect(encrypted.url == (try MxcUri("mxc://example.org/enc")))
    }

    /// A store with the room joined.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Stickers", members: [PresentationStore.alice])
        return store
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum Hoisted {
    /// A fixture text.
    static let literal1 = #"{"body":"waving cat","url":"mxc://example.org/cat","info":{"w":128,"h":96,"mimetype":"image/png"}}"#
    /// A fixture text.
    static let literal2 = #"{"url":"mxc://example.org/enc","key":{"kty":"oct","key_ops":["encrypt","decrypt"],"alg":"A256CTR","k":"AAAA","ext":true},"iv":"AAAA","hashes":{"sha256":"AAAA"},"v":"v2"}"#
}
