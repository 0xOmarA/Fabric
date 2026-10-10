import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// DC 16's budget test (attack R1-P13, backbone 9.1 "Store budget"; PLAN W13.1): a year of encrypted traffic with
/// eviction on stays under the store budget, residue included.
///
/// The year runs at the store level through the production writers of `CompactionStore` (sync batches merged at the
/// live end with their page boundaries, Megolm sessions delivered and every event decrypted by EI's `CryptoIngest`,
/// the account's read receipt at the newest event) with the jobs an owner drains after its commits: the runtime's
/// `compaction` job over its real participants and PN's `notify.prune`. Megolm sessions rotate every 100 messages, as
/// senders do, so the year also accumulates the inbound sessions EI keeps for good. Each room-day is followed by a
/// drain, as an owner drains after its commits, and the store's live bytes are read after every drain.
@Suite(.scratchDirectory, .serialized)
struct SimulatedYearTests {
    /// `simulatedYearStaysUnderTheStoreLimit` at one thousandth of R1-P13's volume (one room of 50 events a day, a
    /// budget of 4 MB, the newest 5 events of the room kept): after every drain of the year the store's live bytes are
    /// within the budget, eviction ran (the room holds far fewer events than it received), and the residue of evicted
    /// events is bounded: the replay guard and the decrypted payloads follow the retained events and no evicted event
    /// leaves an `event` row. Larger volumes run in `SimulatedYearLongTests`; residue per event does not depend on the
    /// scale, because events, sessions and budget shrink together.
    @Test(.timeLimit(.minutes(30))) func simulatedYearStaysUnderTheStoreLimit() async throws {
        // Arrange
        let year = SimulatedYear.thousandth
        let store = try await CompactionStore.make(named: "year")

        // Act
        let run = try await year.run(on: store)

        // Assert
        #expect(run.days == 365)
        #expect(run.received == year.eventsPerYear)
        #expect(run.peakLiveAfterDrain <= year.budget, "peak live bytes after a drain: \(run.peakLiveAfterDrain)")
        #expect(run.retainedEvents < year.eventsPerYear / 10, "retained events: \(run.retainedEvents)")
        #expect(run.final.indexUses == run.final.decrypted)
        #expect(run.final.decrypted <= run.retainedEvents)
        #expect(run.final.events <= run.retainedEvents + Int64(year.rooms) * 10)
        #expect(run.final.inboundSessions == Int64(year.sessionsPerYear))
        await store.release()
    }
}

/// `simulatedYearStaysUnderTheStoreLimit` at larger volumes, run by `scripts/test.sh long`: one hundredth of R1-P13's
/// volume always, and the full volume (50 encrypted rooms of 1,000 events a day, 18,250,000 in the year, under the
/// default 4 GB budget with DC 16's 5,000 newest events of each room kept) when `FABRIC_SIMULATED_YEAR=full` asks for it,
/// because the full year takes hours even in a release build (`swift test -c release`).
@Suite(.scratchDirectory, .serialized)
struct SimulatedYearLongTests {
    /// Every drain of the year leaves the store within its budget, with the residue bounds of the unit run.
    @Test(.timeLimit(.minutes(1_200)), arguments: SimulatedYear.longScales)
    func simulatedYearStaysUnderTheStoreLimitAtLargerVolumes(year: SimulatedYear) async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "year-\(year.rooms)-\(year.eventsPerRoomPerDay)")

        // Act
        let run = try await year.run(on: store)

        // Assert
        #expect(run.days == 365)
        #expect(run.received == year.eventsPerYear)
        #expect(run.peakLiveAfterDrain <= year.budget, "peak live bytes after a drain: \(run.peakLiveAfterDrain)")
        #expect(run.retainedEvents < year.eventsPerYear / 10, "retained events: \(run.retainedEvents)")
        #expect(run.final.indexUses == run.final.decrypted)
        #expect(run.final.decrypted <= run.retainedEvents)
        #expect(run.final.events <= run.retainedEvents + Int64(year.rooms) * 10)
        #expect(run.final.inboundSessions == Int64(year.sessionsPerYear))
        await store.release()
    }
}

/// One simulated year of encrypted traffic (attack R1-P13): its scale and how it is run.
struct SimulatedYear: Sendable, CustomTestStringConvertible {
    /// Encrypted rooms receiving traffic.
    let rooms: Int
    /// Events each room receives a day.
    let eventsPerRoomPerDay: Int
    /// The store budget.
    let budget: StoreBytes
    /// The newest events of a room eviction keeps.
    let keptNewestEvents: Int

    /// Messages a sender encrypts with one Megolm session before it rotates (the common client default).
    static let messagesPerSession = 100
    /// Events per sync batch.
    static let eventsPerBatch = 100
    /// Days in the year.
    static let days = 365

    /// R1-P13's volume: 50 rooms, 50,000 events a day, the default 4 GB budget, DC 16's 5,000 kept events.
    static let full = SimulatedYear(rooms: 50, eventsPerRoomPerDay: 1_000, budget: .defaultBudget, keptNewestEvents: 5_000)

    /// One hundredth of it: one room of 500 events a day, 40 MB, 50 kept events.
    static let hundredth = SimulatedYear(
        rooms: 1, eventsPerRoomPerDay: 500, budget: try! StoreBytes(40_000_000), keptNewestEvents: 50)

    /// One thousandth of it: one room of 50 events a day, 4 MB, 5 kept events.
    static let thousandth = SimulatedYear(rooms: 1, eventsPerRoomPerDay: 50, budget: try! StoreBytes(4_000_000), keptNewestEvents: 5)

    /// The volumes of the long suite: one hundredth, and the full one when `FABRIC_SIMULATED_YEAR=full`.
    static var longScales: [SimulatedYear] {
        ProcessInfo.processInfo.environment["FABRIC_SIMULATED_YEAR"] == "full" ? [hundredth, full] : [hundredth]
    }

    /// `<rooms> rooms × <events> a day` in the test's name.
    var testDescription: String {
        "\(rooms) rooms × \(eventsPerRoomPerDay) a day"
    }

    /// Events of the whole year.
    var eventsPerYear: Int {
        rooms * eventsPerRoomPerDay * Self.days
    }

    /// Megolm sessions the senders use over the year.
    var sessionsPerYear: Int {
        rooms * Self.days * ((eventsPerRoomPerDay + Self.messagesPerSession - 1) / Self.messagesPerSession)
    }

    /// The compaction policy of the year: production's, with this year's budget and kept events.
    var policy: CompactionPolicy {
        CompactionPolicy.standard.lowered(keptNewestEvents: keptNewestEvents, evictableRooms: .every, budget: .fixed(budget))
    }

    /// Runs the year on `store`.
    func run(on store: CompactionStore) async throws -> SimulatedYearRun {
        let rooms = try (0..<rooms).map { try RoomId("!year\($0):example.org") }
        for room in rooms {
            try await store.join(room)
            try await store.markEncrypted(room)
        }
        let drain = try drain(on: store)
        var received = 0
        var peak = try StoreBytes(0)
        var sessions = 0
        for day in 0..<Self.days {
            for (index, room) in rooms.enumerated() {
                var sent = 0
                while sent < eventsPerRoomPerDay {
                    let count = min(Self.messagesPerSession, eventsPerRoomPerDay - sent)
                    let newest = try await YearTraffic.messages(
                        count, prefix: "d\(day)r\(index)s\(sent)", in: room, at: YearTraffic.timestamp(day: day, offset: sent), store: store)
                    try await store.read(upTo: newest, in: room)
                    sent += count
                    sessions += 1
                }
                received += eventsPerRoomPerDay
                try await store.endGapWork()
                _ = try await drain.drainAvailable()
                peak = max(peak, try await YearTraffic.live(of: store))
            }
        }
        return SimulatedYearRun(
            days: Self.days, received: received, sessions: sessions, peakLiveAfterDrain: peak,
            retainedEvents: try await YearTraffic.retained(in: rooms, of: store), final: try await YearResidue.read(from: store))
    }

    /// The owner's drain of the year's jobs.
    private func drain(on store: CompactionStore) throws -> JobDrain {
        var jobs = DeferredJobRegistry()
        try jobs.register(store.job(policy: policy))
        try jobs.register(NotifyPruneJob())
        return JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .agent)
    }
}

/// What a simulated year measured.
struct SimulatedYearRun: Sendable {
    /// Days simulated.
    let days: Int
    /// Events received.
    let received: Int
    /// Megolm sessions used.
    let sessions: Int
    /// The most live bytes the store held after any drain.
    let peakLiveAfterDrain: StoreBytes
    /// Message events left in the rooms' main sequences at the end.
    let retainedEvents: Int64
    /// The residue classes at the end.
    let final: YearResidue
}

/// The row counts of the classes eviction must keep bounded (DC 16 table) at the end of the year.
struct YearResidue: Sendable, Equatable {
    /// `event` rows.
    let events: Int64
    /// `event_ref` rows.
    let references: Int64
    /// `decrypted_event` rows.
    let decrypted: Int64
    /// `megolm_index_use` rows (the replay guard).
    let indexUses: Int64
    /// `inbound_megolm` rows (kept for good by design).
    let inboundSessions: Int64
    /// `notify_candidate` rows.
    let candidates: Int64

    /// The counts in `store` now.
    static func read(from store: CompactionStore) async throws -> YearResidue {
        YearResidue(
            events: try await store.count(.events), references: try await store.count(.eventReferences),
            decrypted: try await store.count(.decrypted), indexUses: try await store.count(.indexUses),
            inboundSessions: try await store.count(.inboundSessions), candidates: try await store.count(.candidates))
    }
}

/// The traffic of the year, written through `CompactionStore`'s production writers.
enum YearTraffic {
    /// The first day's homeserver time, in milliseconds.
    static let start: Int64 = 1_700_000_000_000

    /// A message's server timestamp: `offset` milliseconds into `day`.
    static func timestamp(day: Int, offset: Int) -> Int64 {
        start + Int64(day) * 86_400_000 + Int64(offset)
    }

    /// Places `count` messages from Alice, encrypted with one new Megolm session whose inbound copy is delivered first,
    /// in sync batches at the live end, and decrypts them; returns the newest event's ID.
    static func messages(_ count: Int, prefix: String, in room: RoomId, at first: Int64, store: CompactionStore) async throws -> EventId {
        var session = try Megolm.newOutbound()
        let initial = session
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        var events: [TestEvent] = []
        for index in 0..<count {
            let payload: JSONValue = [
                "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(body(prefix, index))], "room_id": room.jsonValue(),
            ]
            let encryption = try Megolm.encrypt(session, payload.encoded())
            session = encryption.successor
            let content = EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: sessionId)))
            events.append(
                TestEvent(
                    id: "$\(prefix)-\(index)", sender: CompactionStore.alice, type: "m.room.encrypted",
                    content: String(decoding: content.jsonValue().encoded(), as: UTF8.self), timestamp: first + Int64(index)))
        }
        try await deliver(initial, to: room, store: store)
        try await store.syncBatches(events, prefix: prefix, in: room, batch: SimulatedYear.eventsPerBatch)
        try await decrypt(events, in: room, at: first, store: store)
        return try EventId("$\(prefix)-\(count - 1)")
    }

    /// A message body of about a hundred characters, with words the search index tokenises.
    static func body(_ prefix: String, _ index: Int) -> String {
        "Message \(index) of \(prefix): the community talks about releases, builds, reviews, meetings and the weather today."
    }

    /// Delivers the inbound copy of `session` at index 0, as a room key from a backup.
    static func deliver(_ session: MegolmOutboundState, to room: RoomId, store: CompactionStore) async throws {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let secrets = try OlmAccountSecrets.generate()
        let version = try BackupVersion("1")
        let decryption = store.crypto.decryption
        try await store.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: secrets.identityKey.publicKey, user: try txn.intern(CompactionStore.alice), claimedEd25519: secrets.signingKey.publicKey)
            _ = try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)], in: &txn)
        }
    }

    /// Decrypts the stored `events` with `CryptoIngest`.
    static func decrypt(_ events: [TestEvent], in room: RoomId, at first: Int64, store: CompactionStore) async throws {
        let crypto = store.crypto
        let ids = try events.map { try EventId($0.id) }
        let contents = try events.map { try EncryptedEventContent(json: try JSONDocument.parse(Array($0.content.utf8)).root) }
        try await store.write { txn throws(StoreFailure) in
            var refs: [EncryptedEventRef] = []
            for (id, content) in zip(ids, contents) {
                guard case .interned(let reference) = try txn.lookup(id) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an encrypted event of the year is not stored"))
                }
                refs.append(
                    EncryptedEventRef(
                        nid: reference.nid, id: id, sender: CompactionStore.alice, originServerTimestamp: ServerInstant(milliseconds: first),
                        content: content))
            }
            _ = try crypto.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
        }
    }

    /// The store's live bytes now.
    static func live(of store: CompactionStore) async throws -> StoreBytes {
        try await store.read { snapshot throws(StoreFailure) in try StoreSpace.measure(in: snapshot).live }
    }

    /// The message events left in the main sequences of `rooms`.
    static func retained(in rooms: [RoomId], of store: CompactionStore) async throws -> Int64 {
        var total: Int64 = 0
        for room in rooms {
            total += Int64(try await store.main(of: room).filter { $0.kind == 1 }.count)
        }
        return total
    }
}
