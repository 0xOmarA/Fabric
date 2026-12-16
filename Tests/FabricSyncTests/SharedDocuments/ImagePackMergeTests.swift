import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// Compatibility for stored room image-pack edits, including the version-three description patch.
struct ImagePackMergeTests {
    /// Adding, renaming and describing merge onto the latest copy keeping the pack's unknown keys, the other images in
    /// their order with their own unknown keys, and the `pack` object's unknown keys; a rename keeps the image's place.
    @Test func editKeepsUnknownKeysAndOtherImages() throws {
        let latest = try Self.object(
            #"{"images":{"a":{"url":"mxc://x/a","org.x":1},"b":{"url":"mxc://x/b"}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#)
        let add = try Self.keyed(.addImage(NewPackImage(shortcode: try ImagePackShortcode("c"), url: try MxcUri("mxc://x/c"), body: "C", info: nil)))
        let rename = try Self.keyed(.renameImage(from: "a", to: try ImagePackShortcode("a2")))
        let describe = try Self.keyed(.describe(.displayName("Q")))
        let clear = try Self.keyed(.describe(.displayName(nil)))
        let remove = try Self.keyed(.removeImage("b"))

        let outcomes = [add, rename, describe, clear, remove].map { SharedDocumentMerge.merge($0, onto: .present(latest), policy: .waitForUser) }

        #expect(
            outcomes == [
                .write(
                    .content(
                        try Self.object(
                            #"{"images":{"a":{"url":"mxc://x/a","org.x":1},"b":{"url":"mxc://x/b"},"c":{"url":"mxc://x/c","body":"C"}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#
                        ))),
                .write(
                    .content(
                        try Self.object(
                            #"{"images":{"a2":{"url":"mxc://x/a","org.x":1},"b":{"url":"mxc://x/b"}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#))),
                .write(
                    .content(
                        try Self.object(
                            #"{"images":{"a":{"url":"mxc://x/a","org.x":1},"b":{"url":"mxc://x/b"}},"pack":{"display_name":"Q","org.y":2},"org.z":3}"#))),
                .write(.content(try Self.object(#"{"images":{"a":{"url":"mxc://x/a","org.x":1},"b":{"url":"mxc://x/b"}},"pack":{"org.y":2},"org.z":3}"#))),
                .write(.content(try Self.object(#"{"images":{"a":{"url":"mxc://x/a","org.x":1}},"pack":{"display_name":"P","org.y":2},"org.z":3}"#))),
            ])
    }

    /// Describing an image sets or clears its `body` in place: the image keeps its place among the others and its own
    /// unknown keys, the pack keeps everything else; a description already there is applied without a write, and one of
    /// an image another editor removed meanwhile fails its precondition instead of bringing the image back.
    @Test func describingAnImageKeepsItsPlace() throws {
        let latest = try Self.object(#"{"images":{"a":{"url":"mxc://x/a","body":"old","org.x":1},"b":{"url":"mxc://x/b"},"c":{"url":"mxc://x/c"}},"org.z":3}"#)
        let described = try Self.object(#"{"images":{"a":{"url":"mxc://x/a","body":"old","org.x":1},"b":{"url":"mxc://x/b","body":"Bee"},"c":{"url":"mxc://x/c"}},"org.z":3}"#)
        let set = try Self.keyed(.describeImage("b", body: "Bee"))
        let clear = try Self.keyed(.describeImage("a", body: nil))
        let missing = try Self.keyed(.describeImage("z", body: "Zed"))

        let setOutcome = SharedDocumentMerge.merge(set, onto: .present(latest), policy: .waitForUser)
        let clearOutcome = SharedDocumentMerge.merge(clear, onto: .present(latest), policy: .waitForUser)
        let again = SharedDocumentMerge.merge(set, onto: .present(described), policy: .waitForUser)
        let gone = SharedDocumentMerge.merge(missing, onto: .present(latest), policy: .waitForUser)

        #expect(setOutcome == .write(.content(described)))
        #expect(clearOutcome == .write(.content(try Self.object(#"{"images":{"a":{"url":"mxc://x/a","org.x":1},"b":{"url":"mxc://x/b"},"c":{"url":"mxc://x/c"}},"org.z":3}"#))))
        #expect(again == .alreadyApplied)
        #expect(gone == .preconditionFailed(.present(latest)))
    }

    /// The description edit is stored as `["describeImage", shortcode, body]`, or without the body when it clears it, and
    /// reads back as the same edit inside its keyed document edit.
    @Test func describeImageRoundTripsItsStoredForm() throws {
        let patches: [ImagePackPatch] = [.describeImage("b", body: "Bee"), .describeImage("b", body: nil)]

        let stored = patches.map { $0.jsonValue() }
        let keyed = try patches.map(Self.keyed)
        let read = try keyed.map { try KeyedDocumentEdit(json: JSONDocument.parse($0.jsonValue().encoded()).root) }

        #expect(stored == [["describeImage", "b", "Bee"], ["describeImage", "b"]])
        #expect(read == keyed)
    }

    /// The keyed edit of `patch` on the `cats` pack.
    static func keyed(_ patch: ImagePackPatch) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.imagePack(RoomId("!room:example.org"), StateKey("cats"), patch))
    }

    /// The object a JSON text encodes, member order as written.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }
}
