import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// Search over encrypted history with real Megolm (C95, C96; EI L2): every ciphertext and session key is
/// vodozemac 0.10's, the decryption service is EI's, and the index reads its results through
/// `DecryptedPayloadSearchSource`. DC's sync engine arrives in a later package, so a batch's timeline and its
/// step 5 run as one transaction here, the way the batch applier runs them.
@Suite(.serialized, .scratchDirectory)
struct SearchDecryptionInteropTests {
    /// The room.
    static let room = (try? RoomId("!encrypted:fabric.test")) ?? SearchDecryptionInteropTests.unreachableRoom
    /// The sender.
    static let bob = (try? UserId("@bob:fabric.test")) ?? SearchDevice.alice

    /// C96 regression: a room of 1,000 messages, the first 500 sent before the room was encrypted, then 449
    /// encrypted messages whose key Fabric holds, 50 encrypted with a session whose key has not arrived, and one
    /// malformed message. After the batches and the job: 949 are searchable, coverage says 50 wait for keys and 1
    /// is unindexable, and one query finds messages on both sides of the encryption switch. Then the missing key
    /// arrives: in the delivering transaction the 50 decrypt and become searchable, and nothing waits any more.
    @Test func thousandMessagesWithMalformedAndUtdsCoverageThenKeys() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let device = try await SearchDevice.create()
            let groups = try await VodozemacGroup.create(oracle, count: 2)
            let held = groups[0]
            let missing = groups[1]
            _ = try await device.deliver(held, room: Self.room, creator: Self.bob)
            let clear = (0..<500).map { index in
                RoomItem(id: Self.event("clear\(index)"), sender: Self.bob, timestamp: 1_000_000 + Int64(index), body: .text("ledger entry \(index)"), malformed: false)
            }
            let malformed = RoomItem(id: Self.event("bad"), sender: Self.bob, timestamp: 1_000_500, body: .text(""), malformed: true)
            let readable = try await Self.encrypt(count: 449, from: 501, group: held, oracle: oracle)
            let waiting = try await Self.encrypt(count: 50, from: 950, group: missing, oracle: oracle)
            let items = clear + [malformed] + readable + waiting
            var summaries: [RoomDecryptionSummary] = []
            for start in stride(from: 0, to: items.count, by: 100) {
                summaries.append(try await device.store(Array(items[start..<min(start + 100, items.count)]), in: Self.room))
            }
            try await device.drain()
            let beforeHits = try await device.search("ledger entry")
            let beforeCoverage = try await device.coverage(of: Self.room)

            // Act
            let delivery = try await device.deliver(missing, room: Self.room, creator: Self.bob)
            let afterHits = try await device.search("ledger entry")
            let afterCoverage = try await device.coverage(of: Self.room)
            let audit = try await device.audit([Self.room])

            // Assert
            #expect(summaries.map(\.decrypted).reduce(0, +) == 449)
            #expect(beforeHits.count == 949)
            #expect(beforeCoverage == SearchCoverage(history: .gapsRemain, waitingForKeys: 50, indexing: 0, unindexable: 1))
            #expect(Set(beforeHits.map(\.event)).isSuperset(of: ["clear0", "clear499", "enc501", "enc949"].map(Self.event)))
            #expect(delivery.stored == 1)
            #expect(afterHits.count == 999)
            #expect(Set(afterHits.map(\.event)).isSuperset(of: waiting.map(\.id)))
            #expect(afterCoverage == SearchCoverage(history: .gapsRemain, waitingForKeys: 0, indexing: 0, unindexable: 1))
            #expect(audit.mismatches.isEmpty)
        }
    }

    /// C95, C96 (EI 1.20): encrypted messages stored before their key are not searchable and count as waiting for
    /// keys; the key's delivery decrypts them in its own transaction, the `decryption` mark brings them to the
    /// index in that transaction, and a query right after the delivery's commit finds every one, without the job.
    @Test func lateKeyMakesEventsSearchable() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let device = try await SearchDevice.create()
            let group = try #require(try await VodozemacGroup.create(oracle, count: 1).first)
            let items = try await Self.encrypt(count: 40, from: 0, group: group, oracle: oracle)
            _ = try await device.store(items, in: Self.room)
            let before = try await device.search("ledger entry")
            let waiting = try await device.coverage(of: Self.room)

            // Act
            let delivery = try await device.deliver(group, room: Self.room, creator: Self.bob)
            let after = try await device.search("ledger entry")
            let coverage = try await device.coverage(of: Self.room)

            // Assert
            #expect(before.isEmpty)
            #expect(waiting?.waitingForKeys == 40)
            #expect(delivery.lateKeys.decrypted == 40)
            #expect(Set(after.map(\.event)) == Set(items.map(\.id)))
            #expect(after.map(\.key) == after.map(\.key).sorted(by: >))
            #expect(coverage?.waitingForKeys == 0)
            #expect(coverage?.indexing == 0)
        }
    }

    /// `count` text messages "ledger entry <n>" encrypted by vodozemac with `group`, numbered from `first`.
    static func encrypt(count: Int, from first: Int, group: VodozemacGroup, oracle: Vodozemac) async throws -> [RoomItem] {
        let plans = (first..<(first + count)).map { index in
            MegolmEvents.Plan(
                group: group, id: event("enc\(index)"), sender: bob, payload: MegolmEvents.text("ledger entry \(index)", room: room))
        }
        return try await MegolmEvents.encrypt(plans, with: oracle).enumerated().map { offset, built in
            RoomItem(id: built.id, sender: built.sender, timestamp: 1_000_000 + Int64(first + offset), body: .encrypted(built.content), malformed: false)
        }
    }

    /// `$<name>`.
    static func event(_ name: String) -> EventId {
        (try? EventId("$\(name)")) ?? unreachableEvent
    }

    /// A room ID literal that cannot fail to parse; reaching it is a broken test.
    private static var unreachableRoom: RoomId {
        preconditionFailure("the test room ID literal is valid")
    }

    /// An event ID literal that cannot fail to parse; reaching it is a broken test.
    private static var unreachableEvent: EventId {
        preconditionFailure("test event ID literals are valid")
    }
}
