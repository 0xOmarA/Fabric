import FabricCore
import FabricCrypto
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The bound on a catch-up message held for its sender's device list (PN 1.7.6), through `LedgerDeadlines` on a manual
/// time source over the production composition: carol's key arrives over Olm from a device the store does not hold while
/// her list waits for a query that nothing answers, and her two-hour-old message is then placed by a catch-up response
/// and decrypted in the same commit. Its ranking grants it an individual present, which waits for the list; the timer's
/// 30 s context grace posts it with the sentence, and carol's settled list posts it with its text before the grace.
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

    /// Joins the room, follows carol's list (never queried), delivers her session's key from a device the store does
    /// not hold and places her two-hour-old message in a catch-up response that decrypts it, with the timer running;
    /// returns that device's secrets.
    static func holdCatchUpMessage(_ unit: ComposedAccountUnit, time: ManualTimeSource) async throws -> OlmAccountSecrets {
        try await unit.join(room, members: [carol, dave])
        try await unit.track(carol)
        let secrets = try OlmAccountSecrets.generate()
        var session = try Megolm.newOutbound()
        try await unit.deliver(
            session, in: room, creator: carol, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey))
        try await unit.placeEncrypted(event.rawValue, body: "secret plans", from: carol, in: room, session: &session, age: 2 * 60 * 60 * 1_000)
        await time.settle()
        return secrets
    }

    /// The held message is posted 30 s of awake time after its catch-up response, and not a second sooner, with the
    /// sentence carol's pending list still gives.
    @Test func heldCatchUpMessageIsPostedWhenItsGraceExpires() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = HeldPlaceholderUpdateDeadlineTests.start(unit, time: time)
        _ = try await Self.holdCatchUpMessage(unit, time: time)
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
        #expect(kinds == ["unverified device"])
    }

    /// carol's list arrives before the grace, naming the device and no cross-signing identity: the held message is
    /// posted with its text at once, and the grace's expiry posts nothing more.
    @Test func settledListPostsTheHeldCatchUpMessageWithItsText() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = HeldPlaceholderUpdateDeadlineTests.start(unit, time: time)
        let secrets = try await Self.holdCatchUpMessage(unit, time: time)

        // Act
        try await unit.applyDeviceList(of: Self.carol, devices: [try DeviceId("CAROLPHONE"): secrets])
        await time.settle()
        let afterList = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await time.advance(by: LedgerDeadlines.contextGrace)
        let kinds = try await HeldPlaceholderUpdateDeadlineTests.kinds(unit)
        await HeldPlaceholderUpdateDeadlineTests.stop(timer)
        await unit.release()

        // Assert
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
        let secrets = try await Self.holdCatchUpMessage(unit, time: time)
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
