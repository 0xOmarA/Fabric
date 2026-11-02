import FabricCore
import FabricCrypto
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The bound on a placeholder's update held for its sender's device list (PN 1.7.6), through `LedgerDeadlines` on a
/// manual time source over the production composition: carol's message is placed undecryptable, the timer's 8 s
/// decryption grace shows its placeholder, and its key then arrives over Olm from a device the store does not hold
/// while carol's list waits for a query that nothing answers. The update waits; the timer's 30 s update grace posts it
/// with the sentence, for this owner and for a new owner that takes over the store, and carol's settled list posts it
/// with its text before the grace.
@Suite(.scratchDirectory)
struct HeldPlaceholderUpdateDeadlineTests {
    /// The room.
    static let room = try! RoomId("!late:fabric.test")
    /// The sender whose list waits for a query.
    static let carol = try! UserId("@carol:fabric.test")
    /// Another member, so the room is a group whose encrypted messages notify.
    static let dave = try! UserId("@dave:fabric.test")

    /// Starts `LedgerDeadlines` over `unit` as a tracked task of `time`.
    static func start(_ unit: ComposedAccountUnit, time: ManualTimeSource) -> Task<Void, Never> {
        let deadlines = LedgerDeadlines(
            ledger: unit.ledger, writer: unit.writer, readers: unit.readers, feed: unit.feed, homeserver: UnknownHomeserverClock(),
            time: time.timeSource)
        return time.activity.root("test.ledgerDeadlines") { _ = try? await deadlines.run() }
    }

    /// Stops the timer `task`.
    static func stop(_ task: Task<Void, Never>) async {
        task.cancel()
        await task.value
    }

    /// Joins the room, follows carol's list (never queried), places her message undecryptable, lets the running timer
    /// show its placeholder and delivers its key from carol's device the store does not hold; returns that device's
    /// secrets.
    static func holdPlaceholderUpdate(_ unit: ComposedAccountUnit, time: ManualTimeSource) async throws -> OlmAccountSecrets {
        try await unit.join(room, members: [carol, dave])
        try await unit.track(carol)
        let secrets = try OlmAccountSecrets.generate()
        let first = try Megolm.newOutbound()
        var session = first
        try await unit.placeEncrypted("$late:fabric.test", body: "secret plans", from: carol, in: room, session: &session)
        await time.settle()
        await time.advance(by: LedgerDeadlines.decryptionGrace)
        try await unit.deliver(
            first, in: room, creator: carol, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey))
        await time.settle()
        return secrets
    }

    /// The message notifications in short.
    static func kinds(_ unit: ComposedAccountUnit) async throws -> [String] {
        try await unit.messageTexts().map { text in
            switch text {
            case .newMessage: "new message"
            case .messageFromUnverifiedDevice: "unverified device"
            case .message(_, _, .text(let preview)): "message: " + preview.revealForDisplay()
            default: "other"
            }
        }
    }

    /// The held update is posted 30 s of awake time after the key, and not a second sooner, with the sentence carol's
    /// pending list still gives.
    @Test func heldUpdateIsPostedWhenItsGraceExpires() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = Self.start(unit, time: time)
        _ = try await Self.holdPlaceholderUpdate(unit, time: time)
        let afterKey = try await Self.kinds(unit)

        // Act
        await time.advance(by: LedgerDeadlines.contextGrace - .seconds(1))
        let shortOfTheGrace = try await Self.kinds(unit)
        await time.advance(by: .seconds(1))
        let kinds = try await Self.kinds(unit)
        await Self.stop(timer)
        await unit.release()

        // Assert
        #expect(afterKey == ["new message"])
        #expect(shortOfTheGrace == ["new message"])
        #expect(kinds == ["unverified device"])
    }

    /// A new owner takes over the previous owner's held update when its lease begins: its timer restarts the 30 s grace,
    /// whose expiry posts the update.
    @Test func newOwnerPostsAHeldUpdateWhenItsRestartedGraceExpires() async throws {
        // Arrange
        let earlier = ManualTimeSource()
        let previous = try await ComposedAccountUnit.make()
        let previousTimer = Self.start(previous, time: earlier)
        _ = try await Self.holdPlaceholderUpdate(previous, time: earlier)
        await Self.stop(previousTimer)
        let owner = try await previous.reopened()
        let time = ManualTimeSource()

        // Act
        let timer = Self.start(owner, time: time)
        await time.settle()
        let atTakeOver = try await Self.kinds(owner)
        await time.advance(by: LedgerDeadlines.contextGrace - .seconds(1))
        let shortOfTheGrace = try await Self.kinds(owner)
        await time.advance(by: .seconds(1))
        let kinds = try await Self.kinds(owner)
        await Self.stop(timer)
        await owner.release()

        // Assert
        #expect(atTakeOver == ["new message"])
        #expect(shortOfTheGrace == ["new message"])
        #expect(kinds == ["unverified device"])
    }

    /// carol's list arrives before the grace, naming the device and no cross-signing identity: the update is posted
    /// with its text at once, and the grace's expiry posts nothing more.
    @Test func settledListPostsTheHeldUpdateWithItsText() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await ComposedAccountUnit.make()
        let timer = Self.start(unit, time: time)
        let secrets = try await Self.holdPlaceholderUpdate(unit, time: time)

        // Act
        try await unit.applyDeviceList(of: Self.carol, devices: [try DeviceId("CAROLPHONE"): secrets])
        await time.settle()
        let afterList = try await Self.kinds(unit)
        await time.advance(by: LedgerDeadlines.contextGrace)
        let kinds = try await Self.kinds(unit)
        await Self.stop(timer)
        await unit.release()

        // Assert
        #expect(afterList == ["message: secret plans"])
        #expect(kinds == ["message: secret plans"])
    }
}
