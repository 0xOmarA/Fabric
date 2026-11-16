import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// Key request cancellations (EI 1.22): a key that arrives after its request went out owes the other own devices a
/// cancellation, and a restore, an import or a batch of late keys fulfils hundreds at once. On the owner's Mac each
/// went out at once, about 190 `sendToDevice` in eight seconds after a backup restore; now they wait for
/// `KeyCancellationJob`, which keeps at most `inFlight` cancellations live, each waiting its pace before it sends.
@Suite(.scratchDirectory)
struct KeyCancellationJobTests {
    /// Sixty requests went out; their keys all arrive in one transaction, as from a restore. Nothing is sent in that
    /// transaction; the job starts five cancellations, waits while they are live, starts five more as they go out, and
    /// so on: twelve chunks of five, every request cancelled once, and the pass ends.
    @Test func sixtyKeysArrivingAtOnceAreCancelledFiveAtATime() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let sessions = try await Self.sentRequests(60, in: unit)
        let sendsBefore = try await unit.unit.intents(of: SendToDeviceKind.id)
        let requests = KeyRequests(device: unit.unit.own, creator: unit.creator, policy: .ownDevices)

        // Act
        try await unit.write { txn throws(StoreFailure) in
            for session in sessions {
                try requests.fulfil(session, in: &txn)
            }
        }
        let sendsAtOnce = try await unit.unit.intents(of: SendToDeviceKind.id) - sendsBefore
        let cancellationsAtOnce = try await unit.unit.intents(of: CancelKeyRequestKind.id)
        let job = KeyCancellationJob(creator: unit.creator)
        var started: [Int64] = []
        var heldBack = 0
        for _ in 0..<40 {
            let planning = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let budget) = planning else {
                let passOpen = try await unit.read { snapshot throws(StoreFailure) in
                    !(try JobMarks.next(job: KeyCancellationJob.name, limit: 1, in: snapshot)).isEmpty
                }
                guard passOpen else {
                    break
                }
                heldBack += 1
                try await Self.sendLiveCancellations(sessions, in: unit)
                continue
            }
            let before = try await unit.unit.intents(of: CancelKeyRequestKind.id)
            _ = try await unit.write { txn throws(StoreFailure) in try job.commit(budget, in: &txn) }
            started.append(try await unit.unit.intents(of: CancelKeyRequestKind.id) - before)
        }
        let states = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).map(\.state) }

        // Assert
        #expect(sendsAtOnce == 0, "nothing goes out in the transaction the keys arrive in")
        #expect(cancellationsAtOnce == 0)
        #expect(started == Array(repeating: 5, count: 12) + [0])
        #expect(heldBack == 12, "the pass waits while five cancellations are live")
        #expect(states.count == 60)
        #expect(states.allSatisfy { $0 == .fulfilled })
    }

    /// Three cancellations are owed, fewer than `inFlight`: one chunk starts all three, and while they are live the job
    /// asks for no chunk, since none is owed (every commit wakes the drain, so an empty chunk would wake it again at
    /// once, for as long as their pace); once they went out it asks for an empty one, whose commit ends the pass.
    @Test func whileTheLastCancellationsWaitTheirPaceTheJobAsksForNothing() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let sessions = try await Self.sentRequests(3, in: unit)
        let requests = KeyRequests(device: unit.unit.own, creator: unit.creator, policy: .ownDevices)
        try await unit.write { txn throws(StoreFailure) in
            for session in sessions {
                try requests.fulfil(session, in: &txn)
            }
        }
        let job = KeyCancellationJob(creator: unit.creator)
        let first = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let budget) = first else {
            Issue.record("the pass asked for no first chunk: \(first)")
            return
        }
        _ = try await unit.write { txn throws(StoreFailure) in try job.commit(budget, in: &txn) }

        // Act
        let whileLive = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        try await Self.sendLiveCancellations(sessions, in: unit)
        let afterwards = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        if case .chunk(let last) = afterwards {
            _ = try await unit.write { txn throws(StoreFailure) in try job.commit(last, in: &txn) }
        }
        let passOpen = try await unit.read { snapshot throws(StoreFailure) in
            !(try JobMarks.next(job: KeyCancellationJob.name, limit: 1, in: snapshot)).isEmpty
        }

        // Assert
        #expect(budget == 5)
        if case .chunk(let asked) = whileLive {
            Issue.record("three live and none owed, yet the job asked for a chunk of \(asked)")
        }
        if case .chunk(let last) = afterwards {
            #expect(last == 0)
        } else {
            Issue.record("the pass asked for no chunk to end it")
        }
        #expect(!passOpen, "the pass ended")
    }

    /// A cancellation waits its pace before it sends; when its session is asked again meanwhile (a later undecryptable
    /// event), its wait is over and it sends nothing, and the new request is left as it is.
    @Test func aCancellationWaitsItsPaceAndStandsDownWhenTheSessionIsAskedAgain() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let sessions = try await Self.sentRequests(1, in: unit)
        let session = try #require(sessions.first)
        let own = unit.unit.own
        let requests = KeyRequests(device: own, creator: unit.creator, policy: .ownDevices)
        try await unit.write { txn throws(StoreFailure) in try requests.fulfil(session, in: &txn) }
        let owed = try #require(try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.all(in: snapshot).first })
        let kind = CancelKeyRequestKind(device: own, sender: UnreachableServer(), custody: OpenCustody())
        let room = unit.room
        let payload = RequestKeyPayload(session: session, room: room, requestID: owed.requestID, stage: .planned)

        // Act
        let frozen = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, payload, in: &txn) }
        guard case .awaitObservation(.send, let waiting) = frozen else {
            Issue.record("the cancellation did not wait to send: \(frozen)")
            return
        }
        let beforeAsking = try await unit.read { snapshot throws(StoreFailure) in try kind.isObserved(.send, waiting, in: snapshot) }
        try await unit.write { txn throws(StoreFailure) in
            try requests.ensure(session, room: room, roomNid: try txn.intern(room), in: &txn)
        }
        let afterAsking = try await unit.read { snapshot throws(StoreFailure) in try kind.isObserved(.send, waiting, in: snapshot) }
        let recorded = try await unit.write { txn throws(StoreFailure) in try kind.record(.send, ToDeviceDelivery(), waiting, in: &txn) }
        let state = try await unit.read { snapshot throws(StoreFailure) in try KeyRequestStore.request(for: session, in: snapshot) }

        // Assert
        if case .remote(_, .observation(let deadline)) = kind.placement(of: .send) {
            #expect(deadline == KeyCancellationLimits.standard.pace)
        } else {
            Issue.record("the send is not an observed wait: \(kind.placement(of: .send))")
        }
        #expect(beforeAsking == .notYet)
        #expect(afterAsking == .observed)
        if case .succeeded = recorded {} else {
            Issue.record("the cancellation did not end: \(recorded)")
        }
        guard case .found(let request) = state else {
            Issue.record("the session has no request")
            return
        }
        #expect(request.state == .pending)
        #expect(request.requestID != owed.requestID)
    }

    /// `count` sessions that stay unreadable, a cross-signed own device to ask, this device cross-signed by the same
    /// identity (an own device answers only a verified one, so an unverified device opens no request), and one request per
    /// session sent.
    static func sentRequests(_ count: Int, in unit: DecryptionUnit) async throws -> [FabricCore.MegolmSessionId] {
        let bob = try UserId("@bob:fabric.test")
        var sessions: [FabricCore.MegolmSessionId] = []
        for index in 0..<count {
            let initial = try Megolm.newOutbound()
            var outbound = initial
            let refs = try await unit.events(["$cancel\(index):fabric.test"], from: bob, session: &outbound)
            _ = try await unit.decrypt(refs)
            sessions.append(try MegolmSessionIdText.of(initial))
        }
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let mac = try identity.deviceKeys(own.device, secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let requests = KeyRequests(device: own, creator: unit.creator, policy: .ownDevices)
        let room = unit.room
        let all = sessions
        try await unit.write { txn throws(StoreFailure) in
            try identity.install([phone, mac], in: &txn)
            try identity.markVerifiedHere(in: &txn)
            let roomNid = try txn.intern(room)
            for session in all {
                try requests.ensure(session, room: room, roomNid: roomNid, in: &txn)
                try KeyRequestStore.setState(.sent, of: session, in: &txn)
            }
        }
        return sessions
    }

    /// Records every live cancellation as sent, as its intent's `record` does after its pace.
    static func sendLiveCancellations(_ sessions: [FabricCore.MegolmSessionId], in unit: DecryptionUnit) async throws {
        try await unit.write { txn throws(StoreFailure) in
            for session in sessions {
                if case .found(let request) = try KeyRequestStore.request(for: session, in: txn), request.state == .cancelling, request.intent != nil {
                    try KeyRequestStore.setState(.fulfilled, of: session, in: &txn)
                }
            }
        }
    }
}
