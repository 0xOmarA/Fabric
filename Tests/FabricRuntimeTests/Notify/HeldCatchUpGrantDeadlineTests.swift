import FabricCore
import FabricCrypto
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Catch-up grants for a decryptable message through the production notification ledger and its manual-clock deadlines.
/// A listed device can notify immediately without a cross-signing signature. A pending device-list query can delay the
/// grant until its answer or the 30 s context deadline. The notification includes the message text in each case.
@Suite(.scratchDirectory)
struct HeldCatchUpGrantDeadlineTests {
    /// The room.
    static let room = HeldPlaceholderUpdateDeadlineTests.room
    /// The sender whose list waits for a query.
    static let carol = HeldPlaceholderUpdateDeadlineTests.carol
    /// Another member, so the room is a group whose encrypted messages notify.
    static let dave = HeldPlaceholderUpdateDeadlineTests.dave
    /// The message.
    static let event = try! EventId("$caughtUp:fabric.test")

    /// Places and decrypts carol's two-hour-old message in a catch-up response. When requested, settles her list
    /// first with a cross-signing identity and a phone she has not signed. Returns the phone's secrets.
    static func placeCatchUpMessage(_ unit: ComposedAccountUnit, time: ManualTimeSource, listSettled: Bool = false) async throws -> OlmAccountSecrets {
        try await unit.join(room, members: [carol, dave])
        try await unit.track(carol)
        let secrets = try OlmAccountSecrets.generate()
        let phone = try DeviceId("CAROLPHONE")
        let curve = secrets.identityKey.publicKey
        let signing = secrets.signingKey.publicKey
        let evidence: SenderEvidence
        if listSettled {
            try await unit.applyDeviceList(of: carol, devices: [phone: secrets])
            let identity = try UnitCrossSigning.create(for: carol)
            let unsigned = try identity.deviceKeys(phone, secrets: secrets, crossSigned: false)
            try await unit.write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in try identity.install([unsigned], in: &txn) }
            evidence = .device(phone, curve25519: curve, ed25519: signing)
        } else {
            evidence = .pendingDevice(curve25519: curve, claimedEd25519: signing)
        }
        var session = try Megolm.newOutbound()
        try await unit.deliver(session, in: room, creator: carol, curve: curve, ed25519: signing, evidence: evidence)
        try await unit.placeEncrypted(event.rawValue, body: "secret plans", from: carol, in: room, session: &session, age: 2 * 60 * 60 * 1_000)
        await time.settle()
        return secrets
    }

    /// A catch-up grant from a listed unsigned device posts the full text with no device-list hold.
    @Test func catchUpMessageFromAnUnsignedDevicePostsImmediately() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = HeldPlaceholderUpdateDeadlineTests.start(unit, time: time)

        // Act
        _ = try await Self.placeCatchUpMessage(unit, time: time, listSettled: true)
        let afterResponse = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await time.advance(by: LedgerDeadlines.contextGrace)
        let afterGrace = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await HeldPlaceholderUpdateDeadlineTests.stop(timer)
        await unit.release()

        // Assert
        #expect(afterResponse == ["message: secret plans"])
        #expect(afterGrace == ["message: secret plans"])
    }

    /// When the device-list answer never arrives, the message posts with its full text at the context deadline.
    @Test func catchUpMessagePostsItsTextWhenTheDeviceQueryGraceExpires() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = HeldPlaceholderUpdateDeadlineTests.start(unit, time: time)
        _ = try await Self.placeCatchUpMessage(unit, time: time)
        let afterResponse = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)

        // Act
        await time.advance(by: LedgerDeadlines.contextGrace - .seconds(1))
        let shortOfTheGrace = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await time.advance(by: .seconds(1))
        let kinds = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await HeldPlaceholderUpdateDeadlineTests.stop(timer)
        await unit.release()

        // Assert
        #expect(afterResponse == [])
        #expect(shortOfTheGrace == [])
        #expect(kinds == ["message: secret plans"])
    }

    /// carol's list arrives before the grace, naming the device and no cross-signing identity: the held message is
    /// posted with its text at once, and the grace's expiry posts nothing more.
    @Test func settledListPostsTheHeldCatchUpMessageWithItsText() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = HeldPlaceholderUpdateDeadlineTests.start(unit, time: time)
        let secrets = try await Self.placeCatchUpMessage(unit, time: time)
        let beforeList = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)

        // Act
        try await unit.applyDeviceList(of: Self.carol, devices: [try DeviceId("CAROLPHONE"): secrets])
        await time.settle()
        let afterList = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await time.advance(by: LedgerDeadlines.contextGrace)
        let kinds = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await HeldPlaceholderUpdateDeadlineTests.stop(timer)
        await unit.release()

        // Assert
        #expect(beforeList.isEmpty)
        #expect(afterList == ["message: secret plans"])
        #expect(kinds == ["message: secret plans"])
    }

    /// The production source asks for a sender's list before it evaluates the message's authenticity: once carol's
    /// list is settled, whether her message waits costs exactly the statements of the list read, while her pending
    /// list costs the authenticity's reads besides.
    @Test func settledListCostsOnlyTheListRead() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = HeldPlaceholderUpdateDeadlineTests.start(unit, time: time)
        let secrets = try await Self.placeCatchUpMessage(unit, time: time)
        await HeldPlaceholderUpdateDeadlineTests.stop(timer)
        let pending = try await Self.measure(unit)
        try await unit.applyDeviceList(of: Self.carol, devices: [try DeviceId("CAROLPHONE"): secrets])

        // Act
        let settled = try await Self.measure(unit)
        await unit.release()

        // Assert
        #expect(pending.waits)
        #expect(pending.steps > pending.listSteps)
        #expect(!settled.waits)
        #expect(settled.steps == settled.listSteps)
    }

    /// Whether carol's message waits for her list by `StoredMessageAuthenticity` and the statement steps that took,
    /// with the steps of the list read alone, each in a transaction of its own.
    static func measure(_ unit: ComposedAccountUnit) async throws -> SourceCost {
        let source = StoredMessageAuthenticity(device: ComposedAccountUnit.own)
        let (waits, steps) = try await unit.write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the message was not placed"))
            }
            let start = txn.statementSteps
            let waits = try source.awaitsSenderDevices(of: reference.nid, sentBy: carol, in: txn)
            return (waits, txn.statementSteps - start)
        }
        let listSteps = try await unit.write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            guard case .interned = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the message was not placed"))
            }
            let start = txn.statementSteps
            _ = try TrustGraph.isListAwaitingQuery(of: carol, in: txn)
            return txn.statementSteps - start
        }
        return SourceCost(waits: waits, steps: steps, listSteps: listSteps)
    }
}

/// What one `awaitsSenderDevices` call of the production source answered and cost.
struct SourceCost: Sendable {
    /// Its answer.
    let waits: Bool
    /// Its statement steps.
    let steps: Int64
    /// The steps of the list read alone.
    let listSteps: Int64
}
