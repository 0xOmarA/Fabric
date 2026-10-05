import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The incremental relations index equals a rebuild from primary data (DC 4.1, 20.4, C89).
///
/// Weaker oracle: the rebuild is Fabric's own (`RelationsIndex.rebuild` and its digest). It is combined
/// with the hand-computed expectations of the other suites in this folder and with tuwunel in
/// `RelationsInteropTests`.
@Suite(.scratchDirectory)
struct IncrementalRelationsTests {
    /// Random interleavings of messages, edits (valid and invalid, encrypted and later decrypted),
    /// reactions with and without variation selectors, thread replies, references, relations to events that
    /// arrive later, redactions before and after their targets, cross-room relations, outgoing reactions and
    /// edits, thread slots and main-sequence placements, over three rooms and many seeds: after every commit
    /// the stored rows of every room have the digest of a rebuild, and rebuilding at the end rewrites
    /// exactly the rows that were stored.
    @Test(arguments: Array(UInt64(1)...UInt64(16)))
    func incrementalRelationsEqualRebuild(seed: UInt64) async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        var scenario = RelationsScenario(seed: seed)
        var mismatches: [String] = []

        // Act
        for step in 0..<100 {
            try await scenario.step(fixture)
            let report = try await fixture.audit(scenario.rooms)
            mismatches += report.mismatches.map { "seed \(seed) step \(step): \($0.scope)" }
        }
        let before = try await scenario.storedDigests(fixture)
        try await scenario.rebuildAll(fixture)
        let after = try await scenario.storedDigests(fixture)

        // Assert
        #expect(mismatches == [])
        #expect(before == after)
        #expect(scenario.storedEvents > 100)
    }
}

/// A seeded generator of relation-heavy commits.
struct RelationsScenario {
    /// The rooms.
    let rooms = ["a", "b", "c"].map(RoomID.make)
    /// The users.
    private let users = [RelationsFixture.alice, RelationsFixture.bob, RelationsFixture.carol]
    /// Reaction keys, with and without variation selectors.
    private let keys = ["👍", "👍\u{FE0F}", "❤", "❤\u{FE0F}", "🎉"]
    /// The number of event names, so targets may name events that arrive later.
    private let names = 160
    /// The generator.
    private var generator: ScenarioGenerator
    /// The next event name to create.
    private var next = 0
    /// The room each created event went to.
    private var roomOf: [Int: RoomId] = [:]
    /// Encrypted edits not decrypted yet.
    private var encrypted: [Int] = []
    /// Thread replies with their roots, not slotted yet.
    private var replies: [Int: Int] = [:]
    /// Events placed in a main sequence.
    private var placed: Set<Int> = []
    /// The next main-sequence major per room.
    private var majors: [RoomId: Int64] = [:]
    /// Outgoing items still queued, with their target and room.
    private var queued: [QueuedItem] = []
    /// The number of queued items created.
    private var queuedCount = 0
    /// Sync batch names used for live appends.
    private var batches = 0

    /// A scenario from `seed`.
    init(seed: UInt64) {
        generator = ScenarioGenerator(seed: seed)
    }

    /// Events created so far.
    var storedEvents: Int { next }

    /// Runs one random commit.
    mutating func step(_ fixture: RelationsFixture) async throws {
        switch generator.below(10) {
        case 0 where !encrypted.isEmpty:
            let index = encrypted.remove(at: generator.below(encrypted.count))
            let room = roomOf[index] ?? rooms[0]
            try await fixture.decrypt(
                Self.id(index), in: room, type: "m.room.message",
                content: generator.below(4) == 0
                    ? ["msgtype": "m.text", "body": "* no new content"]
                    : ["msgtype": "m.text", "body": "* new", "m.new_content": ["msgtype": "m.text", "body": "new"]],
                version: UInt8(generator.below(200)))
        case 1:
            try await outgoing(fixture)
        case 2 where !replies.isEmpty:
            let reply = replies.keys.sorted()[generator.below(replies.count)]
            let root = replies.removeValue(forKey: reply) ?? 0
            batches += 1
            try await fixture.appendLive(
                [ThreadLiveReply(event: Self.id(reply), root: Self.id(root))], room: roomOf[reply] ?? rooms[0],
                nextBatch: "s\(batches)", liveGapSequence: Int64(generator.below(2)))
        case 3:
            try await place(fixture)
        default:
            let room = rooms[generator.below(rooms.count)]
            let events = (0..<(1 + generator.below(5))).compactMap { _ in makeEvent(in: room) }
            try await fixture.store(events, in: room)
        }
    }

    /// The stored digest of every room.
    func storedDigests(_ fixture: RelationsFixture) async throws -> [ProjectionDigest] {
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)
        let rooms = rooms
        return try await fixture.read { snapshot throws(StoreFailure) in
            try rooms.map { room throws(StoreFailure) in try index.storedDigest(.room(room), in: snapshot) }
        }
    }

    /// Rebuilds every room in one commit.
    func rebuildAll(_ fixture: RelationsFixture) async throws {
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)
        let rooms = rooms
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            for room in rooms {
                try index.rebuild(.room(room), in: &txn)
            }
        }
    }

    /// One random event for `room`, or `nil` once every name is used.
    private mutating func makeEvent(in room: RoomId) -> TestEvent? {
        guard next < names else {
            return nil
        }
        let index = next
        next += 1
        roomOf[index] = room
        let name = Self.name(index)
        let sender = users[generator.below(users.count)]
        let target = Self.name(generator.below(names))
        let timestamp = Int64(1_000 + generator.below(50))
        switch generator.below(9) {
        case 0:
            return .edit(name, of: target, "edit \(index)", sender: sender, timestamp: timestamp)
        case 1:
            return .reaction(name, to: target, key: keys[generator.below(keys.count)], sender: sender, timestamp: timestamp)
        case 2:
            let root = generator.below(names)
            replies[index] = root
            return .threadReply(name, root: Self.name(root), "reply \(index)", sender: sender, timestamp: timestamp)
        case 3:
            return .redaction(name, of: target, sender: sender, timestamp: timestamp)
        case 4:
            encrypted.append(index)
            return TestEvent(
                name, type: "m.room.encrypted", sender: sender, timestamp: timestamp,
                content: [
                    "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA",
                    "m.relates_to": ["rel_type": generator.below(3) == 0 ? "m.thread" : "m.replace", "event_id": .string(Self.id(generator.below(names)).rawValue)],
                ])
        case 5:
            return TestEvent(
                name, type: "m.poll.response", sender: sender, timestamp: timestamp,
                content: ["m.relates_to": ["rel_type": "m.reference", "event_id": .string(Self.id(generator.below(names)).rawValue)], "m.selections": ["a"]])
        default:
            return .message(name, "message \(index)", sender: sender, timestamp: timestamp)
        }
    }

    /// Queues or unqueues an outgoing reaction or edit of the user.
    private mutating func outgoing(_ fixture: RelationsFixture) async throws {
        if !queued.isEmpty, generator.below(2) == 0 {
            let item = queued.remove(at: generator.below(queued.count))
            try await fixture.unqueue(item.transaction, target: item.target, in: item.room)
            return
        }
        guard next > 0 else {
            return
        }
        let index = generator.below(next)
        let room = roomOf[index] ?? rooms[0]
        queuedCount += 1
        let transaction = "txn-\(queuedCount)"
        if generator.below(2) == 0 {
            try await fixture.queueReaction(transaction, key: keys[generator.below(keys.count)], to: Self.id(index), in: room)
        } else {
            try await fixture.queueEdit(transaction, of: Self.id(index), body: "queued \(queuedCount)", in: room)
        }
        queued.append(QueuedItem(transaction: transaction, target: Self.id(index), room: room))
    }

    /// Places a few stored events of one room in its main sequence.
    private mutating func place(_ fixture: RelationsFixture) async throws {
        let room = rooms[generator.below(rooms.count)]
        let candidates = (0..<next).filter { roomOf[$0] == room && !placed.contains($0) }
        let chosen = Array(candidates.shuffled(using: &generator).prefix(1 + generator.below(3)))
        guard !chosen.isEmpty else {
            return
        }
        let start = majors[room] ?? 1
        majors[room] = start + Int64(chosen.count) + Int64(generator.below(3))
        placed.formUnion(chosen)
        try await fixture.place(chosen.map(Self.id), in: room, from: start)
    }

    /// The name of event `index`.
    private static func name(_ index: Int) -> String {
        "ev\(index)"
    }

    /// The ID of event `index`.
    private static func id(_ index: Int) -> EventId {
        EventID.make(name(index))
    }
}

/// One queued outgoing item of the scenario.
private struct QueuedItem {
    /// Its transaction ID.
    let transaction: String
    /// Its target.
    let target: EventId
    /// Its room.
    let room: RoomId
}

/// A deterministic generator for reproducible scenarios (SplitMix64).
struct ScenarioGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator starting at `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// A value in `0..<bound`.
    mutating func below(_ bound: Int) -> Int {
        Int.random(in: 0..<bound, using: &self)
    }
}
