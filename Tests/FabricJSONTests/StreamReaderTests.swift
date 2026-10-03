import FabricJSON
import Testing

extension FabricJSONSuite {
    /// The two-pass stream reader over in-memory and source bodies (backbone 2.1, 2.2; DC 6.4). The footprint
    /// tests over real spill files are in FabricCoreTests, beside `FileByteSource`.
    @Suite struct StreamReaderTests {
        /// A small sync-shaped body in tuwunel's byte order: `rooms` before `to_device` and `account_data`.
        private static let roomsFirstBody = """
            {"next_batch":"s72","rooms":{"join":{"!a:x":{"timeline":{"events":[{"type":"m.room.message","event_id":"$1"}]},
            "state":{"events":[{"type":"m.room.name","state_key":"","content":{"name":"A"}}]}},
            "!b:x":{"timeline":{"events":[]}}},"invite":{"!c:x":{"invite_state":{"events":[]}}},"leave":"broken"},
            "to_device":{"events":[{"type":"m.room_key"}]},"account_data":{"events":[{"type":"m.push_rules"}]},
            "device_one_time_keys_count":{"signed_curve25519":50}}
            """

        /// What `items()` yields, as `section:<path>` and `member:<group>/<key>` labels.
        private func labels(of reader: JSONStreamReader) throws -> [String] {
            var items = reader.items()
            var labels: [String] = []
            while let item = try items.next() {
                switch item {
                case .section(let section, _): labels.append("section:" + section.path.map(\.rawValue).joined(separator: "."))
                case .member(let member, _): labels.append("member:\(member.group.rawValue)/\(member.key.rawValue)")
                }
            }
            return labels
        }

        /// The raw bytes of every item in order.
        private func rawItems(of reader: JSONStreamReader) throws -> [[UInt8]] {
            var items = reader.items()
            var raws: [[UInt8]] = []
            while let item = try items.next() {
                switch item {
                case .section(_, let view), .member(_, let view): raws.append(view.raw.bytes)
                }
            }
            return raws
        }

        /// Reader level of the acceptance test: tuwunel writes `rooms` before `to_device` and `account_data`
        /// (attack R2-PERFORMANCE-10), and the reader still yields every head section before any room, for
        /// in-memory and source bodies alike; the sync-level variant runs in W6.1.
        @Test func roomsBeforeHeadBodyAppliesHeadFirst() throws {
            // Arrange
            let bytes = Array(Self.roomsFirstBody.utf8)

            // Act
            let memory = try JSONStreamReader(body: .memory(bytes), layout: .syncResponse)
            let file = try JSONStreamReader(body: .source(MemorySource(bytes: bytes)), layout: .syncResponse)

            // Assert
            let expected = [
                "section:next_batch", "section:rooms.leave", "section:to_device", "section:account_data",
                "section:device_one_time_keys_count", "member:join/!a:x", "member:join/!b:x", "member:invite/!c:x",
            ]
            #expect(try labels(of: memory) == expected)
            #expect(try labels(of: file) == expected)
            #expect(try rawItems(of: memory) == rawItems(of: file))
            #expect(memory.members.first?.arrays.map(\.count) == [1])
            #expect(memory.members.first?.arrays.map(\.placement) == [.inline])
        }

        /// Parts honour both the element and byte limits of the part budget, an element larger than the byte
        /// budget is yielded alone rather than split or dropped, and in-memory and source bodies part
        /// identically.
        @Test func partsRespectTheByteBudgetAndKeepOversizedElementsAlone() throws {
            // Arrange
            let big = String(repeating: "b", count: 3_000)
            let elements = [10, 10, 10, big.count, 10, 10].enumerated().map { index, length in
                #"{"state_key":"\#(index)","pad":"\#(String(repeating: "p", count: length))"}"#
            }
            let body = #"{"rooms":{"join":{"!r:x":{"state":{"events":[\#(elements.joined(separator: ","))]}}}}}"#
            let layout = JSONStreamLayout(
                fanOutKey: "rooms", partitionPaths: [["state", "events"]], partBudget: try PartBudget(maxElements: 3, maxBytes: 1_000))

            // Act
            let partKeys = try [JSONBody.memory(Array(body.utf8)), .source(MemorySource(bytes: Array(body.utf8)))].map { source in
                let reader = try JSONStreamReader(body: source, layout: layout)
                let array = try #require(reader.members.first?.partitions.first)
                var parts = try reader.parts(of: array)
                var keys: [[String]] = []
                while let part = try parts.next() {
                    keys.append(try part.elements.map { try $0.member("state_key").string() })
                }
                return keys
            }

            // Assert
            #expect(partKeys[0] == [["0", "1", "2"], ["3"], ["4", "5"]])
            #expect(partKeys[1] == partKeys[0])
        }

        /// Pass 1 validates the whole body before pass 2 yields anything, so a grammar error late in the body
        /// fails the read before any section is applied, at the same offset for memory and source bodies.
        @Test func brokenGrammarAnywhereFailsBeforeAnythingIsYielded() throws {
            // Arrange
            let body = #"{"to_device":{"events":[]},"rooms":{"join":{"!a:x":{"timeline":{"events":[1,2,]}}}}}"#

            // Act
            let memory = Result { try JSONStreamReader(body: .memory(Array(body.utf8)), layout: .syncResponse) }
            let file = Result { try JSONStreamReader(body: .source(MemorySource(bytes: Array(body.utf8))), layout: .syncResponse) }

            // Assert
            let offset = body.utf8.count - "]}}}}}".utf8.count
            #expect(throws: JSONStreamError.grammar(.unexpectedByte(UInt8(ascii: "]"), offset: offset))) { try memory.get() }
            #expect(throws: JSONStreamError.grammar(.unexpectedByte(UInt8(ascii: "]"), offset: offset))) { try file.get() }
        }

        /// A source that stops being readable partway through is an unreadable body at that offset, never a
        /// shorter valid one.
        @Test func sourceThatFailsMidBodyIsReportedAsUnreadable() throws {
            // Arrange
            let bytes = Array(Self.roomsFirstBody.utf8)
            let source = MemorySource(bytes: bytes, failure: .from(offset: 100))

            // Act
            let result = Result { try JSONStreamReader(body: .source(source), layout: .syncResponse) }

            // Assert
            #expect(throws: JSONStreamError.grammar(.unreadable(offset: 100))) { try result.get() }
        }
    }
}
