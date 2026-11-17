import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The headless image-pack editor (`image_packs.md`) over a real store and DC 13.3's merge rule of `m.room.image_pack`:
/// the shortcode grammar and uniqueness are refused with typed reasons before anything is recorded, the power to send
/// the pack's state event decides, a new pack never takes an existing state key, and each merged change keeps every
/// image and key it does not name.
@Suite(.scratchDirectory)
struct ImagePackEditorTests {
    /// The room the packs are edited in.
    static let room = AdminHarness.room
    /// The editor of the account's user.
    static let editor = ImagePackEditor(user: AdminHarness.me)
    /// A pack of the room under `cats`.
    static let cats = ImagePackID(room: AdminHarness.room, stateKey: "cats")

    /// A shortcode follows `1*100(ALPHA / DIGIT / "-" / "_")`: spaces, colons, non-ASCII letters, an empty text and more
    /// than 100 bytes (a 101-byte text of one ASCII letter and fifty two-byte letters included) are refused with their
    /// reason, and 100 ASCII bytes are not; the editor refuses an image under such a shortcode before recording anything.
    @Test func shortcodeGrammarRejectsSpacesColonsAndOver100Bytes() async throws {
        // Arrange
        let harness = try await Self.adminRoom(packs: [PackState("cats", #"{"images":{"cat":{"url":"mxc:@x/cat"}}}"#)])
        let texts = ["a b", "a:b", "é", "", String(repeating: "x", count: 101), "a" + String(repeating: "é", count: 50), String(repeating: "x", count: 100), "Cat-sit_2"]

        // Act
        let verdicts = texts.map { text -> ShortcodeViolation? in
            do throws(ShortcodeViolation) {
                _ = try ImagePackShortcode(text)
                return nil
            } catch {
                return error
            }
        }
        let url = try Self.uri("new")
        let refused = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.addImage("a b", url: url, body: nil, info: nil, to: Self.cats, in: snapshot)
        }

        // Assert
        #expect(verdicts == [.invalidCharacter(" "), .invalidCharacter(":"), .invalidCharacter("é"), .empty, .tooLong(bytes: 101), .tooLong(bytes: 101), nil, nil])
        #expect(refused == .invalidShortcode(.invalidCharacter(" ")))
    }

    /// A shortcode the pack holds is refused for an added and for a renamed image; and when another editor took it
    /// between the check and the write, the merge fails its precondition instead of overwriting their image.
    @Test func duplicateShortcodeIsRefused() async throws {
        // Arrange
        let harness = try await Self.adminRoom(packs: [PackState("cats", #"{"images":{"cat":{"url":"mxc:@x/cat"},"dog":{"url":"mxc:@x/dog"}}}"#)])
        let latest = try Self.object(#"{"images":{"cat":{"url":"mxc:@x/cat"},"new":{"url":"mxc:@x/theirs"}}}"#)

        // Act
        let other = try Self.uri("other")
        let added = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.addImage("cat", url: other, body: nil, info: nil, to: Self.cats, in: snapshot)
        }
        let renamed = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.rename("dog", to: "cat", in: Self.cats, in: snapshot)
        }
        let mine = try Self.uri("mine")
        let edit = try await harness.read { snapshot throws(StoreFailure) in
            try? Self.editor.addImage("new", url: mine, body: nil, info: nil, to: Self.cats, in: snapshot)
        }
        let merged = try #require(edit).edit

        // Assert
        #expect(added == .duplicateShortcode("cat"))
        #expect(renamed == .duplicateShortcode("cat"))
        #expect(SharedDocumentMerge.merge(merged, onto: .present(latest), policy: .waitForUser) == .preconditionFailed(.present(latest)))
    }

    /// Adding, renaming and describing merge onto the latest copy keeping the pack's unknown keys, the other images in
    /// their order with their own unknown keys, and the `pack` object's unknown keys; a rename keeps the image's place.
    @Test func editKeepsUnknownKeysAndOtherImages() throws {
        // Arrange
        let latest = try Self.object(
            #"{"images":{"a":{"url":"mxc:@x/a","org.x":1},"b":{"url":"mxc:@x/b"}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#)
        let add = try Self.keyed(.addImage(NewPackImage(shortcode: try ImagePackShortcode("c"), url: try Self.uri("c"), body: "C", info: nil)))
        let rename = try Self.keyed(.renameImage(from: "a", to: try ImagePackShortcode("a2")))
        let describe = try Self.keyed(.describe(.displayName("Q")))
        let clear = try Self.keyed(.describe(.displayName(nil)))
        let remove = try Self.keyed(.removeImage("b"))

        // Act
        let outcomes = [add, rename, describe, clear, remove].map { SharedDocumentMerge.merge($0, onto: .present(latest), policy: .waitForUser) }

        // Assert
        #expect(
            outcomes == [
                .write(
                    .content(
                        try Self.object(
                            #"{"images":{"a":{"url":"mxc:@x/a","org.x":1},"b":{"url":"mxc:@x/b"},"c":{"url":"mxc:@x/c","body":"C"}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#
                        ))),
                .write(
                    .content(
                        try Self.object(
                            #"{"images":{"a2":{"url":"mxc:@x/a","org.x":1},"b":{"url":"mxc:@x/b"}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#))),
                .write(
                    .content(
                        try Self.object(
                            #"{"images":{"a":{"url":"mxc:@x/a","org.x":1},"b":{"url":"mxc:@x/b"}},"pack":{"display_name":"Q","org.y":2},"org.z":3}"#))),
                .write(.content(try Self.object(#"{"images":{"a":{"url":"mxc:@x/a","org.x":1},"b":{"url":"mxc:@x/b"}},"pack":{"org.y":2},"org.z":3}"#))),
                .write(.content(try Self.object(#"{"images":{"a":{"url":"mxc:@x/a","org.x":1}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#))),
            ])
    }

    /// Describing an image sets or clears its `body` in place: the image keeps its place among the others and its own
    /// unknown keys, the pack keeps everything else; a description already there is applied without a write, and one of
    /// an image another editor removed meanwhile fails its precondition instead of bringing the image back.
    @Test func describingAnImageKeepsItsPlace() throws {
        // Arrange
        let latest = try Self.object(#"{"images":{"a":{"url":"mxc:@x/a","body":"old","org.x":1},"b":{"url":"mxc:@x/b"},"c":{"url":"mxc:@x/c"}},"org.z":3}"#)
        let described = try Self.object(#"{"images":{"a":{"url":"mxc:@x/a","body":"old","org.x":1},"b":{"url":"mxc:@x/b","body":"Bee"},"c":{"url":"mxc:@x/c"}},"org.z":3}"#)
        let set = try Self.keyed(.describeImage("b", body: "Bee"))
        let clear = try Self.keyed(.describeImage("a", body: nil))
        let missing = try Self.keyed(.describeImage("z", body: "Zed"))

        // Act
        let setOutcome = SharedDocumentMerge.merge(set, onto: .present(latest), policy: .waitForUser)
        let clearOutcome = SharedDocumentMerge.merge(clear, onto: .present(latest), policy: .waitForUser)
        let again = SharedDocumentMerge.merge(set, onto: .present(described), policy: .waitForUser)
        let gone = SharedDocumentMerge.merge(missing, onto: .present(latest), policy: .waitForUser)

        // Assert
        #expect(setOutcome == .write(.content(described)))
        #expect(clearOutcome == .write(.content(try Self.object(#"{"images":{"a":{"url":"mxc:@x/a","org.x":1},"b":{"url":"mxc:@x/b"},"c":{"url":"mxc:@x/c"}},"org.z":3}"#))))
        #expect(again == .alreadyApplied)
        #expect(gone == .preconditionFailed(.present(latest)))
    }

    /// The description edit is stored as `["describeImage", shortcode, body]`, or without the body when it clears it, and
    /// reads back as the same edit inside its keyed document edit.
    @Test func describeImageRoundTripsItsStoredForm() throws {
        // Arrange
        let patches: [ImagePackPatch] = [.describeImage("b", body: "Bee"), .describeImage("b", body: nil)]

        // Act
        let stored = patches.map { $0.jsonValue() }
        let keyed = try patches.map(Self.keyed)
        let read = try keyed.map { try KeyedDocumentEdit(json: JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(stored == [["describeImage", "b", "Bee"], ["describeImage", "b"]])
        #expect(read == keyed)
    }

    /// The editor describes only an image the pack holds, refusing another shortcode before anything is recorded, and
    /// writes blank text as a cleared description.
    @Test func describeImageNeedsTheImageAndClearsBlankText() async throws {
        // Arrange
        let harness = try await Self.adminRoom(packs: [PackState("cats", #"{"images":{"cat":{"url":"mxc:@x/cat"}}}"#)])

        // Act
        let refused = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.describeImage("dog", body: "A dog", in: Self.cats, in: snapshot)
        }
        let blank = try await harness.read { snapshot throws(StoreFailure) in
            try? Self.editor.describeImage("cat", body: " \n ", in: Self.cats, in: snapshot)
        }
        let named = try await harness.read { snapshot throws(StoreFailure) in
            try? Self.editor.describeImage("cat", body: "A cat", in: Self.cats, in: snapshot)
        }

        // Assert
        #expect(refused == .imageNotFound("dog"))
        #expect(blank?.edit == (try Self.keyed(.describeImage("cat", body: nil))))
        #expect(named?.edit == (try Self.keyed(.describeImage("cat", body: "A cat"))))
    }

    /// A new pack's state key is the slug of its name, made unique among the room's image-pack keys (a deleted pack's
    /// key included); without a name it is `pack`. Its creation writes an empty pack with the given description, and
    /// fails its precondition when another editor created a pack under that key meanwhile.
    @Test func newPackGetsAUniqueStateKey() async throws {
        // Arrange
        let harness = try await Self.adminRoom(packs: [PackState("cats", #"{"images":{}}"#), PackState("cats_2", "{}")])

        // Act
        let named = try await harness.read { snapshot throws(StoreFailure) in
            try? Self.editor.create(in: Self.room, displayName: "Cats!", avatar: nil, usage: [.emoticon], in: snapshot)
        }
        let unnamed = try await harness.read { snapshot throws(StoreFailure) in
            try? Self.editor.create(in: Self.room, displayName: nil, avatar: nil, usage: nil, in: snapshot)
        }
        let edit = try #require(named).edit
        let taken = try Self.object(#"{"images":{"x":{"url":"mxc:@x/x"}}}"#)

        // Assert
        #expect(named?.pack == ImagePackID(room: Self.room, stateKey: "cats_3"))
        #expect(unnamed?.pack == ImagePackID(room: Self.room, stateKey: "pack"))
        #expect(edit.key == .state(Self.room, try EventType("m.room.image_pack"), StateKey("cats_3")))
        #expect(
            SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
                == .write(.content(try Self.object(#"{"images":{},"pack":{"display_name":"Cats!","usage":["emoticon"]}}"#))))
        #expect(SharedDocumentMerge.merge(edit, onto: .present(taken), policy: .waitForUser) == .preconditionFailed(.present(taken)))
    }

    /// Deleting a pack writes `{}` (a state event cannot be removed), which every reader treats as no pack; a pack
    /// already `{}` is deleted without a write.
    @Test func deletePackWritesEmptyContent() async throws {
        // Arrange
        let harness = try await Self.adminRoom(packs: [PackState("cats", #"{"images":{"cat":{"url":"mxc:@x/cat"}},"pack":{"display_name":"Cats"}}"#)])
        let latest = try Self.object(#"{"images":{"cat":{"url":"mxc:@x/cat"}},"pack":{"display_name":"Cats"}}"#)

        // Act
        let edit = try await harness.read { snapshot throws(StoreFailure) in try? Self.editor.delete(Self.cats, in: snapshot) }
        let delete = try #require(edit).edit

        // Assert
        #expect(SharedDocumentMerge.merge(delete, onto: .present(latest), policy: .waitForUser) == .write(.content(JSONObject())))
        #expect(SharedDocumentMerge.merge(delete, onto: .present(JSONObject()), policy: .waitForUser) == .alreadyApplied)
        #expect((try? ImagePackContent(json: try JSONDocument.parse(Array("{}".utf8)).root)) == nil)
    }

    /// The power to send `m.room.image_pack` decides: in a room whose power levels leave the account below the state
    /// level, every change is refused with the level it needs; a pack the store does not hold cannot be edited.
    @Test func editsNeedThePowerToSendThePacksStateEvent() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(Self.room, extra: [try Self.packEvent("cats", #"{"images":{"cat":{"url":"mxc:@x/cat"}}}"#)])

        // Act
        let dog = try Self.uri("dog")
        let add = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.addImage("dog", url: dog, body: nil, info: nil, to: Self.cats, in: snapshot)
        }
        let create = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.create(in: Self.room, displayName: "New", avatar: nil, usage: nil, in: snapshot)
        }
        let missing = try await Self.refusal(in: harness) { snapshot throws(ImagePackEditRefusal) in
            try Self.editor.delete(ImagePackID(room: Self.room, stateKey: "nope"), in: snapshot)
        }

        // Assert
        #expect(Self.isBelowLevel(add))
        #expect(Self.isBelowLevel(create))
        #expect(missing == .packNotFound(ImagePackID(room: Self.room, stateKey: "nope")))
    }

    /// An emoticon under 128 by 128 pixels, or without a stated size, is added with a warning that stops nothing; one
    /// of 128 by 128 is added without one, and a sticker-only pack warns about no size.
    @Test func smallEmoticonsAreAddedWithAWarning() async throws {
        // Arrange
        let harness = try await Self.adminRoom(packs: [
            PackState("cats", #"{"images":{}}"#), PackState("stickers", #"{"images":{},"pack":{"usage":["sticker"]}}"#),
        ])
        let small = MediaInfo(size: .valid(try PixelSize(width: 64, height: 200)))
        let large = MediaInfo(size: .valid(try PixelSize(width: 128, height: 128)))
        let stickers = ImagePackID(room: Self.room, stateKey: "stickers")
        let url = try Self.uri("image")

        // Act
        let warnings = try await harness.read { snapshot throws(StoreFailure) in
            [
                try? Self.editor.addImage("s", url: url, body: nil, info: small, to: Self.cats, in: snapshot),
                try? Self.editor.addImage("u", url: url, body: nil, info: nil, to: Self.cats, in: snapshot),
                try? Self.editor.addImage("l", url: url, body: nil, info: large, to: Self.cats, in: snapshot),
                try? Self.editor.addImage("t", url: url, body: nil, info: small, to: stickers, in: snapshot),
            ].map { $0?.warnings }
        }

        // Assert
        #expect(warnings == [[.smallEmoticon("s", try PixelSize(width: 64, height: 200))], [.emoticonSizeUnknown("u")], [], []])
    }

    /// A store whose room the account administers (power 100), holding `packs`.
    static func adminRoom(packs: [PackState]) async throws -> AdminHarness {
        let harness = try await AdminHarness.make()
        let state = try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create", in: room),
            RoomEvents.state("m.room.member", AdminHarness.me.rawValue, #"{"membership":"join"}"#, id: "$me", sender: AdminHarness.me.rawValue, in: room),
            RoomEvents.state("m.room.power_levels", "", #"{"users":{"\#(AdminHarness.me.rawValue)":100}}"#, id: "$power", in: room),
        ] + packs.map { try packEvent($0.key, $0.content) }
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: AdminHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        return harness
    }

    /// Whether `refusal` is the room's power levels leaving the account below the level the change needs.
    static func isBelowLevel(_ refusal: ImagePackEditRefusal?) -> Bool {
        guard case .notPermitted(.belowLevel) = refusal else {
            return false
        }
        return true
    }

    /// The pack event of the room under `key`.
    static func packEvent(_ key: String, _ content: String) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.image_pack", key, content.withMxcScheme, id: "$pack-\(key)", in: room)
    }

    /// The editor's refusal of `change` in one snapshot, `nil` when it was not refused.
    static func refusal(
        in harness: AdminHarness, _ change: @escaping @Sendable (borrowing ReadTransaction) throws(ImagePackEditRefusal) -> ImagePackEdit
    ) async throws -> ImagePackEditRefusal? {
        try await harness.read { snapshot throws(StoreFailure) in
            do throws(ImagePackEditRefusal) {
                _ = try change(snapshot)
                return nil
            } catch {
                return error
            }
        }
    }

    /// The keyed edit of `patch` on the `cats` pack.
    static func keyed(_ patch: ImagePackPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.imagePack(room, StateKey("cats"), patch))
    }

    /// `mxc://x/<id>`.
    static func uri(_ id: String) throws -> MxcUri {
        try MxcUri("mxc://x/\(id)")
    }

    /// The object a JSON text encodes, member order as written.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.withMxcScheme.utf8)).root)
    }
}

/// One pack a test room holds: its state key and its content as JSON text.
struct PackState: Sendable {
    /// The state key.
    let key: String
    /// The content.
    let content: String

    /// A pack under `key` with `content`.
    init(_ key: String, _ content: String) {
        self.key = key
        self.content = content
    }
}
