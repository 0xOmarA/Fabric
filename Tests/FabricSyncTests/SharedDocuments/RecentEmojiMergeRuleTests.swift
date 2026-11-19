import FabricCore
import FabricJSON
import FabricSync
import Testing

/// DC 13.3's `m.recent_emoji` rule merged onto chosen latest copies (`recent_emoji.md`): the schema's `total` is a JSON
/// number below 2^53 (`recent_emoji.yaml`), so every spelling of such a number is kept with its exact text; a use moves
/// the emoji to the front and increments its counter without ever writing 2^53; the array is cut to 100 elements from
/// its end. Whole objects are compared, numbers by their text.
struct RecentEmojiMergeRuleTests {
    /// Totals written as `19.0`, `1e2` and `1.5` conform: a use of another emoji keeps all three in order with their
    /// exact text, and a use of each counts on from its value (`20`, `101` as integer text, `2.5`).
    @Test func recentEmojiUseKeepsSchemaConformingNumberTexts() throws {
        // Arrange
        let entries = #"{"emoji":"🎉","total":19.0},{"emoji":"🚀","total":1e2},{"emoji":"🌈","total":1.5}"#
        let document = try Self.object(#"{"recent_emoji":[\#(entries)]}"#)

        // Act
        let thumbs = SharedDocumentMerge.merge(try Self.use("👍"), onto: .present(document), policy: .waitForUser)
        let party = SharedDocumentMerge.merge(try Self.use("🎉"), onto: .present(document), policy: .waitForUser)
        let rocket = SharedDocumentMerge.merge(try Self.use("🚀"), onto: .present(document), policy: .waitForUser)
        let rainbow = SharedDocumentMerge.merge(try Self.use("🌈"), onto: .present(document), policy: .waitForUser)

        // Assert
        #expect(thumbs == .write(.content(try Self.object(#"{"recent_emoji":[{"emoji":"👍","total":1},\#(entries)]}"#))))
        #expect(
            party
                == .write(
                    .content(try Self.object(#"{"recent_emoji":[{"emoji":"🎉","total":20},{"emoji":"🚀","total":1e2},{"emoji":"🌈","total":1.5}]}"#))))
        #expect(
            rocket
                == .write(
                    .content(try Self.object(#"{"recent_emoji":[{"emoji":"🚀","total":101},{"emoji":"🎉","total":19.0},{"emoji":"🌈","total":1.5}]}"#))))
        #expect(
            rainbow
                == .write(
                    .content(try Self.object(#"{"recent_emoji":[{"emoji":"🌈","total":2.5},{"emoji":"🎉","total":19.0},{"emoji":"🚀","total":1e2}]}"#))))
    }

    /// The array keeps at most 100 elements (`recent_emoji.md`'s recommended maximum), cut from its end: a new emoji
    /// pushes the last element out; a 120-element array another client wrote comes back with exactly 100; using the last
    /// element moves it to the front and drops nothing; an element whose emoji no picker knows survives in the middle
    /// and leaves only when a new emoji pushes it past the end.
    @Test func recentEmojiUseCapsAtOneHundredDroppingFromTheEnd() throws {
        // Arrange
        let hundred = Self.document((0..<100).map { "e\($0)" })
        let longer = Self.document((0..<120).map { "e\($0)" })
        let unknownInside = Self.document((0..<100).map { $0 == 50 ? "org.example.parrot" : "e\($0)" })
        let unknownLast = Self.document((0..<100).map { $0 == 99 ? "org.example.parrot" : "e\($0)" })

        // Act
        let pushed = try Self.written(SharedDocumentMerge.merge(try Self.use("new"), onto: .present(hundred), policy: .waitForUser))
        let cut = try Self.written(SharedDocumentMerge.merge(try Self.use("new"), onto: .present(longer), policy: .waitForUser))
        let lastUsed = try Self.written(SharedDocumentMerge.merge(try Self.use("e99"), onto: .present(hundred), policy: .waitForUser))
        let keptInside = try Self.written(SharedDocumentMerge.merge(try Self.use("new"), onto: .present(unknownInside), policy: .waitForUser))
        let pushedOut = try Self.written(SharedDocumentMerge.merge(try Self.use("new"), onto: .present(unknownLast), policy: .waitForUser))
        let movedWithin = try Self.written(SharedDocumentMerge.merge(try Self.use("e0"), onto: .present(unknownLast), policy: .waitForUser))

        // Assert
        #expect(pushed == ["new"] + (0..<99).map { "e\($0)" })
        #expect(cut == ["new"] + (0..<99).map { "e\($0)" })
        #expect(lastUsed == ["e99"] + (0..<99).map { "e\($0)" })
        #expect(keptInside.count == 100)
        #expect(keptInside[51] == "org.example.parrot")
        #expect(pushedOut == ["new"] + (0..<99).map { "e\($0)" })
        #expect(movedWithin == ["e0"] + (1..<99).map { "e\($0)" } + ["org.example.parrot"])
    }

    /// A total never reaches 2^53, which the schema forbids: 2^53 - 2 counts on to 2^53 - 1, 2^53 - 1 stays there with
    /// that exact text, and an element of 2^53 does not conform, so it is dropped and the use starts afresh at 1.
    @Test func recentEmojiUseNeverWritesATotalOfTwoToThe53() throws {
        // Arrange
        let below = try Self.object(#"{"recent_emoji":[{"emoji":"x","total":9007199254740990}]}"#)
        let largest = try Self.object(#"{"recent_emoji":[{"emoji":"x","total":9007199254740991}]}"#)
        let over = try Self.object(#"{"recent_emoji":[{"emoji":"x","total":9007199254740992}]}"#)

        // Act
        let fromBelow = SharedDocumentMerge.merge(try Self.use("x"), onto: .present(below), policy: .waitForUser)
        let fromLargest = SharedDocumentMerge.merge(try Self.use("x"), onto: .present(largest), policy: .waitForUser)
        let fromOver = SharedDocumentMerge.merge(try Self.use("x"), onto: .present(over), policy: .waitForUser)

        // Assert
        #expect(fromBelow == .write(.content(largest)))
        #expect(fromLargest == .write(.content(largest)))
        #expect(fromOver == .write(.content(try Self.object(#"{"recent_emoji":[{"emoji":"x","total":1}]}"#))))
    }

    /// The keyed edit of one use of `emoji`.
    /// The read-back of a use judges by the total it wrote, wherever the emoji stands (audit item 46, B17 of 2026-11-13):
    /// another session that put 🐙 in front between the write and the read-back leaves the use done, so it is not merged
    /// and counted again; a read-back whose 🦊 total is below the written one (the write was overwritten) is not done;
    /// one whose total another use raised further is done. Without the write the read-back still asks for the front.
    @Test func aUsesReadBackComparesTheTotalItWroteNotTheFront() throws {
        // Arrange
        let use = try Self.use("🦊")
        let written = SharedDocumentWrite.content(try Self.object(#"{"recent_emoji":[{"emoji":"🦊","total":2},{"emoji":"🐙","total":2}]}"#))
        let otherInFront = LatestDocument.present(try Self.object(#"{"recent_emoji":[{"emoji":"🐙","total":3},{"emoji":"🦊","total":2}]}"#))
        let overwritten = LatestDocument.present(try Self.object(#"{"recent_emoji":[{"emoji":"🐙","total":3},{"emoji":"🦊","total":1}]}"#))
        let usedAgain = LatestDocument.present(try Self.object(#"{"recent_emoji":[{"emoji":"🦊","total":3},{"emoji":"🐙","total":2}]}"#))

        // Act
        let done = [otherInFront, overwritten, usedAgain].map { SharedDocumentMerge.isEffectPresent(use, in: $0, written: written) }
        let withoutTheWrite = SharedDocumentMerge.isEffectPresent(use, in: otherInFront, written: nil)

        // Assert
        #expect(done == [true, false, true])
        #expect(!withoutTheWrite)
    }

    static func use(_ emoji: String) throws -> KeyedDocumentEdit {
        try KeyedDocumentEdit(.recentEmoji(.used(try RecentEmoji(emoji))))
    }

    /// A document listing `emoji` in order, each used once.
    static func document(_ emoji: [String]) -> JSONObject {
        let entries = emoji.map { text -> JSONValue in
            .object(JSONObject(members: [JSONObject.Member(key: "emoji", value: .string(text)), JSONObject.Member(key: "total", value: 1)]))
        }
        return JSONObject(members: [JSONObject.Member(key: "recent_emoji", value: .array(entries))])
    }

    /// The emoji, in order, of the array `outcome` writes.
    static func written(_ outcome: DocumentMergeOutcome) throws -> [String] {
        guard case .write(.content(let object)) = outcome, case .some(.array(let entries)) = object["recent_emoji"] else {
            throw RecentEmojiMergeRuleTestsError.notAWrite
        }
        return entries.compactMap { entry -> String? in
            guard case .object(let fields) = entry, case .some(.string(let emoji)) = fields["emoji"] else {
                return nil
            }
            return emoji
        }
    }

    /// The object a JSON text encodes, numbers and member order as written.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }
}

/// Why a merge outcome could not be read as a write of the array.
enum RecentEmojiMergeRuleTestsError: Error {
    /// The outcome was not a content write with a `recent_emoji` array.
    case notAWrite
}
