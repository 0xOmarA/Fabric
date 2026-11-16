import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// `e2ee.reRequestKeys` (EI 1.22): when another own cross-signed device appears for a device that holds unreadable
/// history, every such session is asked for once, in batches of at most `inFlight` unsent requests, never all at once.
@Suite(.scratchDirectory)
struct KeyReRequestJobTests {
    /// Sixty sessions stay unreadable on a lone device, which asks for none. A cross-signed own device appears: the pass
    /// opens 25 requests, waits while they are unsent, opens 25 more once they went out, then the last 10, and ends;
    /// every session has exactly one request and no chunk opened more than 25.
    @Test func aNewTrustedOwnDeviceGetsEverySessionAskedOnceInBoundedBatches() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        var sessions: [FabricCore.MegolmSessionId] = []
        for index in 0..<60 {
            let initial = try Megolm.newOutbound()
            var outbound = initial
            let refs = try await unit.events(["$event\(index):fabric.test"], from: bob, session: &outbound)
            _ = try await unit.decrypt(refs)
            sessions.append(try MegolmSessionIdText.of(initial))
        }
        let unasked = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let mac = try identity.deviceKeys(own.device, secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        try await unit.write { txn throws(StoreFailure) in
            let before = try KeyReRequests.askable(of: own, in: txn)
            try identity.install([phone, mac], in: &txn)
            try identity.markVerifiedHere(in: &txn)
            try KeyReRequests.followed(from: before, to: try KeyReRequests.askable(of: own, in: txn), in: &txn)
        }
        let job = KeyReRequestJob(device: own, creator: unit.creator, policy: .ownDevices)

        // Act
        var opened: [Int] = []
        var heldBack = 0
        for _ in 0..<10 {
            let planning = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let budget) = planning else {
                let passOpen = try await unit.read { snapshot throws(StoreFailure) in
                    !(try JobMarks.next(job: KeyReRequestJob.name, limit: 1, in: snapshot)).isEmpty
                }
                guard passOpen else {
                    break
                }
                heldBack += 1
                let all = sessions
                try await unit.write { txn throws(StoreFailure) in
                    for session in all {
                        if case .found(let request) = try KeyRequestStore.request(for: session, in: txn), request.state == .pending {
                            try KeyRequestStore.setState(.sent, of: session, in: &txn)
                        }
                    }
                }
                continue
            }
            let before = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
            _ = try await unit.write { txn throws(StoreFailure) in try job.commit(budget, in: &txn) }
            let after = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
            opened.append(after - before)
        }
        let rows = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot) }
        let marked = try await unit.read { snapshot throws(StoreFailure) in try JobMarks.next(job: KeyReRequestJob.name, limit: 1, in: snapshot) }

        // Assert
        #expect(unasked == 0, "a lone device asks for nothing")
        #expect(opened == [25, 25, 10, 0])
        #expect(heldBack == 2, "the pass waits twice while 25 requests are unsent")
        #expect(rows.count == 60)
        #expect(Set(rows.map(\.requestID)).count == 60)
        #expect(marked.isEmpty, "the pass ended")
    }

    /// The owner's first hour: a Mac that is not verified yet, with a trusted phone on the account, opens no request for
    /// the history it cannot read (the phone answers only a verified device) and its messages say why, never that a key
    /// is being asked for. Verifying the Mac starts the pass, which asks first for what the person is looking at, then
    /// newest to oldest: two at a time, the one session of the room the window shows (older than every other) and the
    /// newest of another room, then the other two of that room, newest first.
    @Test func anUnverifiedMacAsksNothingAndItsVerificationAsksTheShownRoomFirstThenNewest() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let mac = try identity.deviceKeys(own.device, secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        try await unit.write { txn throws(StoreFailure) in
            let before = try KeyReRequests.askable(of: own, in: txn)
            try identity.install([phone], in: &txn)
            try KeyReRequests.followed(from: before, to: try KeyReRequests.askable(of: own, in: txn), in: &txn)
        }
        let bob = try UserId("@bob:fabric.test")
        let shown = try RoomId("!shown:fabric.test")
        let placed: [(room: RoomId, sentAt: Int64)] = [(unit.room, 1_000), (unit.room, 3_000), (unit.room, 2_000), (shown, 500)]
        var sessions: [FabricCore.MegolmSessionId] = []
        var events: [EncryptedEventRef] = []
        for (index, event) in placed.enumerated() {
            let initial = try Megolm.newOutbound()
            var outbound = initial
            let refs = try await unit.events(["$ordered\(index):fabric.test"], from: bob, session: &outbound, in: event.room)
            let room = event.room
            let sentAt = event.sentAt
            let ingest = unit.ingest
            try await unit.write { txn throws(StoreFailure) in
                for ref in refs {
                    try txn.execute(
                        StoredEventInsert.insert, Parameters(ref.nid, try txn.intern(room), try txn.intern(bob), sentAt), effect: .bookkeeping)
                }
                _ = try ingest.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
            }
            sessions.append(try MegolmSessionIdText.of(initial))
            events += refs
        }
        let unverifiedRequests = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).count }
        var unverifiedReasons: [UndecryptableReason?] = []
        for event in events {
            unverifiedReasons.append(try await unit.reason(of: event))
        }
        let passBeforeVerifying = try await unit.read { snapshot throws(StoreFailure) in
            try JobMarks.next(job: KeyReRequestJob.name, limit: 1, in: snapshot)
        }
        let job = KeyReRequestJob(device: own, creator: unit.creator, policy: .ownDevices, limits: KeyReRequestLimits(inFlight: 2))
        let now = TestInstant.now
        let attention = AttentionFacts.app(
            AppAttention(
                window: .keyAndVisible, session: .active, lastInput: .last(now),
                timeline: .showing(
                    VisibleTimeline(account: try AccountKey("00112233445566778899aabbccddeeff"), room: shown, thread: .main, liveEdge: .visible, rows: []))))
        let context = CommitContext(attention: attention, now: now, receivedAt: now)
        let all = sessions

        // Act
        try await unit.write { txn throws(StoreFailure) in
            let before = try KeyReRequests.askable(of: own, in: txn)
            try identity.install([phone, mac], in: &txn)
            try identity.markVerifiedHere(in: &txn)
            try KeyReRequests.followed(from: before, to: try KeyReRequests.askable(of: own, in: txn), in: &txn)
        }
        var batches: [Set<Int>] = []
        for _ in 0..<2 {
            _ = try await unit.unit.bound.writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                try job.commit(2, in: &txn)
            }
            let asked = try await unit.read { snapshot throws(StoreFailure) in
                var asked = Set<Int>()
                for (index, session) in all.enumerated() {
                    if case .found = try KeyRequestStore.request(for: session, in: snapshot) {
                        asked.insert(index)
                    }
                }
                return asked
            }
            batches.append(asked.subtracting(batches.reduce(into: Set<Int>()) { $0.formUnion($1) }))
            try await unit.write { txn throws(StoreFailure) in
                for session in all {
                    if case .found(let request) = try KeyRequestStore.request(for: session, in: txn), request.state == .pending {
                        try KeyRequestStore.setState(.sent, of: session, in: &txn)
                    }
                }
            }
        }

        // Assert
        #expect(unverifiedRequests == 0, "the unverified Mac asks nothing")
        #expect(unverifiedReasons == Array(repeating: .keyNotYetReceived, count: 4), "the rows say why, not that a key is asked for")
        #expect(passBeforeVerifying.isEmpty, "a trusted phone alone starts no pass while the Mac is unverified")
        #expect(batches == [[3, 1], [2, 0]])
    }
}

/// Stores one event row of DC's `event` table with its `origin_ts`, the time the pass orders by.
private enum StoredEventInsert: StoreStatement {
    /// The insert.
    case insert

    /// Event, room, sender and `origin_ts`.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?, ?, ?, 'm.room.encrypted', NULL, ?, 1, 1, NULL, x'7b7d', 2, 1, 1, 2)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
