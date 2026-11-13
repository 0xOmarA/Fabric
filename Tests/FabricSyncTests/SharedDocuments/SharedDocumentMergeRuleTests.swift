import FabricCore
import FabricJSON
import FabricSync
import FabricWork
import Testing

/// DC 13.3's preconditions and create-only rules, merged onto chosen latest copies: what is written, what
/// succeeds without a write, and what ends with the typed `preconditionFailed(latest)`.
struct SharedDocumentMergeRuleTests {
    /// The description a `describeKey` writes.
    static let description = JSONObject(members: [
        JSONObject.Member(key: "algorithm", value: "m.secret_storage.v1.aes-hmac-sha2"), JSONObject.Member(key: "iv", value: "AAAA"),
    ])

    /// `describeKey` writes into an absent ID, succeeds without a write when the same description is there in
    /// another key order, and waits for the user over a different description.
    @Test func describeKeyIsCreateOnly() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.secretStorageKey(try SecretStorageKeyID("K"), .describeKey(Self.description)))
        let reordered = JSONObject(members: Self.description.members.reversed())
        let other = JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.secret_storage.v1.aes-hmac-sha2")])

        // Act
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
        let onSame = SharedDocumentMerge.merge(edit, onto: .present(reordered), policy: .waitForUser)
        let onOther = SharedDocumentMerge.merge(edit, onto: .present(other), policy: .waitForUser)

        // Assert
        #expect(onAbsent == .write(.content(Self.description)))
        #expect(onSame == .alreadyApplied)
        #expect(onOther == .needsAttention(.globalAccountData(try EventType("m.secret_storage.key.K"))))
    }

    /// `clearKey` writes `{}` only over what the operation wrote, succeeds without a write on an absent or
    /// cleared ID, and fails its precondition over anything else, carrying that copy.
    @Test func clearKeyWritesOnlyOverItsOwnDescription() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.secretStorageKey(try SecretStorageKeyID("K"), .clearKey(written: Self.description)))
        let foreign = JSONObject(members: [JSONObject.Member(key: "algorithm", value: "other")])

        // Act
        let onOwn = SharedDocumentMerge.merge(edit, onto: .present(Self.description), policy: .waitForUser)
        let onCleared = SharedDocumentMerge.merge(edit, onto: .present(JSONObject()), policy: .waitForUser)
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
        let onForeign = SharedDocumentMerge.merge(edit, onto: .present(foreign), policy: .waitForUser)

        // Assert
        #expect(onOwn == .write(.content(JSONObject())))
        #expect(onCleared == .alreadyApplied)
        #expect(onAbsent == .alreadyApplied)
        #expect(onForeign == .preconditionFailed(.present(foreign)))
    }

    /// `advanceMarker` edits only its device's entry of `app.fabric.rollback_markers`: it writes over an absent
    /// document or entry and over the same store's lower watermark keeping unknown fields and every other device's
    /// entry, and fails its precondition over another store's entry, a higher watermark, or a map that is not an
    /// object (EI 1.7).
    @Test func advanceMarkerEditsOnlyItsDevicesEntryAndHoldsItsPrecondition() throws {
        // Arrange
        let store = try MarkerStoreID("store-1")
        let edit = try KeyedDocumentEdit(.rollbackMarker(try DeviceId("DEVICE"), .advanceMarker(store, try MarkerWatermark(CustodyWatermark(7)))))
        let other = Self.marker(store: "store-9", watermark: 3, extra: false)
        let lower = Self.markers(["OTHER": other, "DEVICE": Self.marker(store: "store-1", watermark: 5, extra: true)])
        let higher = Self.markers(["DEVICE": Self.marker(store: "store-1", watermark: 9, extra: false)])
        let otherStore = Self.markers(["DEVICE": Self.marker(store: "store-2", watermark: 1, extra: false)])
        let notAMap: JSONObject = ["devices": "DEVICE"]

        // Act
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
        let onOtherOnly = SharedDocumentMerge.merge(edit, onto: .present(Self.markers(["OTHER": other])), policy: .waitForUser)
        let onLower = SharedDocumentMerge.merge(edit, onto: .present(lower), policy: .waitForUser)
        let onHigher = SharedDocumentMerge.merge(edit, onto: .present(higher), policy: .waitForUser)
        let onOtherStore = SharedDocumentMerge.merge(edit, onto: .present(otherStore), policy: .waitForUser)
        let onNotAMap = SharedDocumentMerge.merge(edit, onto: .present(notAMap), policy: .waitForUser)

        // Assert
        let written = Self.marker(store: "store-1", watermark: 7, extra: false)
        #expect(try edit.edit.documentKey() == .globalAccountData(try EventType("app.fabric.rollback_markers")))
        #expect(onAbsent == .write(.content(Self.markers(["DEVICE": written]))))
        #expect(onOtherOnly == .write(.content(Self.markers(["OTHER": other, "DEVICE": written]))))
        #expect(onLower == .write(.content(Self.markers(["OTHER": other, "DEVICE": Self.marker(store: "store-1", watermark: 7, extra: true)]))))
        #expect(onHigher == .preconditionFailed(.present(higher)))
        #expect(onOtherStore == .preconditionFailed(.present(otherStore)))
        #expect(onNotAMap == .preconditionFailed(.present(notAMap)))
    }

    /// An older build's per-device marker is emptied to `{}` and an absent or empty one needs nothing (EI 1.7).
    @Test func retiredMarkerIsEmptied() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.retiredRollbackMarker(try DeviceId("DEVICE")))
        let old = Self.marker(store: "store-1", watermark: 5, extra: false)

        // Act
        let onOld = SharedDocumentMerge.merge(edit, onto: .present(old), policy: .waitForUser)
        let onEmpty = SharedDocumentMerge.merge(edit, onto: .present(JSONObject()), policy: .waitForUser)
        let onAbsent = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)

        // Assert
        #expect(try edit.edit.documentKey() == .globalAccountData(try EventType("app.fabric.rollback_marker.DEVICE")))
        #expect(onOld == .write(.content(JSONObject())))
        #expect(onEmpty == .alreadyApplied)
        #expect(onAbsent == .alreadyApplied)
    }

    /// A power level for a version 12 creator fails its precondition even where the default equals it, and a
    /// level for anyone else changes only that user's entry, keeping string-encoded entries as they were.
    @Test func powerLevelsNeverNameElevatedCreators() throws {
        // Arrange
        let creator = try UserId("@creator:example.org")
        let creators = ElevatedCreators(users: [creator])
        let room = try RoomId("!r:example.org")
        let base = JSONObject(members: [
            JSONObject.Member(key: "users", value: ["@old:example.org": "50"]), JSONObject.Member(key: "users_default", value: 0),
        ])
        let forCreator = try KeyedDocumentEdit(.powerLevels(room, .setUser(creator, try PowerLevel(0)), creators))
        let forBob = try KeyedDocumentEdit(.powerLevels(room, .setUser(try UserId("@bob:example.org"), try PowerLevel(20)), creators))

        // Act
        let creatorOutcome = SharedDocumentMerge.merge(forCreator, onto: .present(base), policy: .waitForUser)
        let bobOutcome = SharedDocumentMerge.merge(forBob, onto: .present(base), policy: .waitForUser)

        // Assert
        #expect(creatorOutcome == .preconditionFailed(.present(base)))
        #expect(
            bobOutcome
                == .write(
                    .content(
                        JSONObject(members: [
                            JSONObject.Member(key: "users", value: ["@old:example.org": "50", "@bob:example.org": 20]),
                            JSONObject.Member(key: "users_default", value: 0),
                        ]))))
    }

    /// A recorded use moves the emoji to the front with its total incremented and keeps an entry whose emoji no
    /// picker knows and one with a fractional total (the schema's `total` is a number), while every element that does
    /// not conform to the schema (a negative total or one of 2^53, no total, an emoji that is not a string, an element
    /// that is not an object) is dropped; a used emoji whose own entry does not conform starts again at 1
    /// (`recent_emoji.md`).
    @Test func recentEmojiUseMovesToFrontAndDropsNonConformingEntries() throws {
        // Arrange
        let document = try JSONObject(
            json: JSONDocument.parse(
                Array(
                    #"""
                    {"recent_emoji":[{"emoji":"🎉","total":2},{"emoji":"💥","total":-3},{"emoji":"org.example.party_parrot","total":4,"org.example.note":"kept"},\#
                    {"emoji":"👍","total":5},"junk",{"emoji":7,"total":1},{"emoji":"🚀"},{"emoji":"🌈","total":1.5},{"emoji":"🔥","total":9007199254740992}],\#
                    "org.example.other":true}
                    """#.utf8)
            ).root)
        let thumbs = try KeyedDocumentEdit(.recentEmoji(.used(try RecentEmoji("👍"))))
        let boom = try KeyedDocumentEdit(.recentEmoji(.used(try RecentEmoji("💥"))))
        let kept = #"{"emoji":"🎉","total":2},{"emoji":"org.example.party_parrot","total":4,"org.example.note":"kept"}"#

        // Act
        let thumbsOutcome = SharedDocumentMerge.merge(thumbs, onto: .present(document), policy: .waitForUser)
        let boomOutcome = SharedDocumentMerge.merge(boom, onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(
            thumbsOutcome
                == .write(.content(try Self.object(#"{"recent_emoji":[{"emoji":"👍","total":6},\#(kept),{"emoji":"🌈","total":1.5}],"org.example.other":true}"#))))
        #expect(
            boomOutcome
                == .write(
                    .content(
                        try Self.object(
                            #"{"recent_emoji":[{"emoji":"💥","total":1},\#(kept),{"emoji":"👍","total":5},{"emoji":"🌈","total":1.5}],"org.example.other":true}"#
                        ))))
    }

    /// The object a JSON text encodes.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }

    /// An `app.fabric.rollback_markers` document holding `entries` in the order given.
    static func markers(_ entries: KeyValuePairs<String, JSONObject>) -> JSONObject {
        ["devices": .object(JSONObject(members: entries.map { JSONObject.Member(key: JSONKey($0.key), value: .object($0.value)) }))]
    }

    /// A marker object.
    static func marker(store: String, watermark: Int64, extra: Bool) -> JSONObject {
        JSONObject(
            members: (extra ? [JSONObject.Member(key: "org.example.extra", value: true)] : []) + [
                JSONObject.Member(key: "store_id", value: .string(store)), JSONObject.Member(key: "watermark", value: .number(JSONNumber(watermark))),
                JSONObject.Member(key: "v", value: 1),
            ])
    }
}
