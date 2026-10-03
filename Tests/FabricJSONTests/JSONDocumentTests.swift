import FabricJSON
import Testing

extension FabricJSONSuite {
    /// Views, materialisation and encoding of parsed documents (backbone 8.1 to 8.3).
    @Suite struct JSONDocumentTests {
        /// Parses a text.
        private func parse(_ text: String) throws -> JSONView {
            try JSONDocument.parse(Array(text.utf8)).root
        }

        /// Keys compare by bytes (backbone 8.5): two spellings that differ only in Unicode normalisation are
        /// distinct members.
        @Test func keysThatDifferOnlyInNormalisationAreDistinctMembers() throws {
            // Arrange
            let view = try parse("{\"caf\u{E9}\":1,\"cafe\u{301}\":2}")

            // Act
            let precomposed = try view.decode(Int64.self, at: JSONKey("caf\u{E9}"))
            let decomposed = try view.decode(Int64.self, at: JSONKey("cafe\u{301}"))

            // Assert
            #expect(precomposed == 1)
            #expect(decomposed == 2)
            #expect(try view.keyUniqueness() == .unique)
        }

        /// A key written once with escapes and once plainly decodes to the same bytes, so the two are
        /// duplicates of one member and the last value wins.
        @Test func escapedAndPlainSpellingsOfOneKeyAreDuplicatesAndTheLastWins() throws {
            // Arrange
            let view = try parse(#"{"a":1,"b":2,"\u0061":3}"#)

            // Act
            let value = try view.decode(Int64.self, at: "a")

            // Assert
            #expect(value == 3)
            #expect(try view.keyUniqueness() == .duplicated)
            #expect(try view.members().map(\.key) == ["a", "b", "a"])
        }

        /// Numbers keep their exact text through materialisation and encoding, so re-sent and stored content
        /// never changes a number's spelling or precision (backbone 8.3).
        @Test func numbersKeepTheirExactTextThroughMaterialisationAndEncoding() throws {
            // Arrange
            let text = #"{"big":123456789012345678901234567890,"exp":1.5E+300,"neg":-0,"frac":0.1000}"#

            // Act
            let encoded = String(decoding: try parse(text).value().encoded(), as: UTF8.self)

            // Assert
            #expect(encoded == text)
            #expect(throws: JSONDecodingError(path: [.key("big")], failure: .numberOutOfRange("123456789012345678901234567890"))) {
                try parse(text).decode(Int64.self, at: "big")
            }
        }

        /// Invalid UTF-8 and lone surrogate escapes are replaced with U+FFFD and marked as repaired, so
        /// display works while strict canonicalisation can still refuse them.
        @Test func invalidUTF8AndLoneSurrogatesAreRepairedAndMarked() throws {
            // Arrange
            let bytes: [UInt8] = Array(#"["\ud83d\ude00","\udc00x",""#.utf8) + [0x61, 0xFF, 0x62] + Array(#""]"#.utf8)

            // Act
            let elements = try JSONDocument.parse(bytes).root.elements()

            // Assert
            #expect(try elements.map { try $0.string() } == ["\u{1F600}", "\u{FFFD}x", "a\u{FFFD}b"])
            #expect(try elements.map { try $0.stringForm() } == [.escaped, .repaired, .repaired])
            #expect(elements[2].raw.bytes == [0x22, 0x61, 0xFF, 0x62, 0x22])
        }

        /// Deep nesting still parses into the tape, while materialising stops with a typed error at the depth
        /// limit, so a hostile document cannot exhaust the stack through a materialised value.
        @Test func deepNestingParsesButMaterialisingStopsAtTheDepthLimit() throws {
            // Arrange
            let text = String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000)

            // Act
            let view = try parse(text)
            let shallow = try parse(String(repeating: "[", count: 128) + String(repeating: "]", count: 128)).value()

            // Assert
            #expect(view.count == 1)
            #expect(throws: JSONDecodingError(path: Array(repeating: .index(0), count: 129), failure: .depthLimitExceeded)) {
                try view.value()
            }
            #expect(shallow.encoded().count == 256)
        }

        /// Collections decode element by element (backbone 8.2, C47): a malformed element is kept inert with
        /// its path, reason and exact bytes, and does not shift or block its neighbours.
        @Test func decodeEachKeepsAMalformedElementInertWithItsPathAndBytes() throws {
            // Arrange
            let view = try parse(#"[1,"two",3]"#)

            // Act
            let decoded = try view.decodeEach(Int64.self)

            // Assert
            #expect(
                decoded == [
                    .valid(1, RawJSON(bytes: Array("1".utf8))),
                    .malformed(
                        RawJSON(bytes: Array(#""two""#.utf8)),
                        JSONDecodingError(.typeMismatch(expected: .number, found: .string))),
                    .valid(3, RawJSON(bytes: Array("3".utf8))),
                ])
        }

        /// Values Fabric builds encode compactly with only the escapes JSON requires, so the bytes sent once
        /// are the bytes resent on retry.
        @Test func builtValuesEncodeCompactlyWithMinimalEscapes() throws {
            // Arrange
            let value: JSONValue = ["msgtype": "m.text", "body": "line\none \"quoted\" \u{1} é", "n": 5, "ok": true, "x": nil]

            // Act
            let encoded = String(decoding: value.encoded(), as: UTF8.self)

            // Assert
            #expect(encoded == #"{"msgtype":"m.text","body":"line\none \"quoted\" \u0001 é","n":5,"ok":true,"x":null}"#)
            #expect(try parse(encoded).value() == value)
        }
    }
}
