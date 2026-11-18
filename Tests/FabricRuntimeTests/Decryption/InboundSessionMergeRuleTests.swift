import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// The merge of a second copy of a held Megolm session (EI 1.21, `InboundSessionMerge`): a copy that starts earlier
/// replaces the held ratchet only when it is the same session from the same sender and its ratchet leads to the held
/// one (third test audit A8). Backup entries, forwards and key files are not authenticated, and a session's ID and
/// signing key are on every message, so anyone could write such a copy; one that replaced a working ratchet would leave
/// every later message unreadable.
@Suite(.scratchDirectory)
struct InboundSessionMergeRuleTests {
    /// Bob's session is held from index 5. A copy from index 0 with the same session ID and signing key over another
    /// ratchet is refused: the held copy keeps index 5, Bob's next message still decrypts, and the earlier messages stay
    /// closed rather than turning into undecryptable garbage.
    @Test func aLowerCopyWhoseRatchetDoesNotLeadToTheHeldOneIsRefused() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let real = try Megolm.newOutbound()
        var session = real
        let early = try await unit.events((0..<7).map { "$m\($0):fabric.test" }, from: bob, session: &session)
        _ = try await unit.deliver(real, at: 5, creator: creator, provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(early)
        let parts = (0..<MegolmRatchet.length).map { _ in UInt8.random(in: 0...255) }
        let forged = MegolmOutboundState(ratchet: try MegolmRatchet(parts: SecretBytes(parts), index: MessageIndex(0)), signingKey: real.signingKey)

        // Act
        let delivery = try await unit.deliver(forged, at: 0, creator: creator, provenance: .backup(try BackupVersion("1")))
        let next = try await unit.events(["$m7:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(early + next)
        let reads = try await Self.reads(early + next, in: unit)

        // Assert
        #expect(delivery.rejected == 1)
        #expect(delivery.improved == 0)
        #expect(reads.prefix(5).allSatisfy { $0 == .closed }, "\(reads)")
        #expect(reads.suffix(3).allSatisfy { $0 == .open }, "\(reads)")
    }

    /// Bob's session is held from index 5. The real ratchet from index 0, delivered as Mallory's (another sender), is
    /// refused: a copy may only extend a session its own sender created, so Bob's earlier messages stay closed.
    @Test func aLowerCopyFromAnotherSenderIsRefused() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let real = try Megolm.newOutbound()
        var session = real
        let early = try await unit.events((0..<7).map { "$s\($0):fabric.test" }, from: bob, session: &session)
        _ = try await unit.deliver(real, at: 5, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(early)

        // Act
        let delivery = try await unit.deliver(
            real, at: 0, creator: try UnitCreator.of(try UserId("@mallory:fabric.test")), provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(early)
        let reads = try await Self.reads(early, in: unit)

        // Assert
        #expect(delivery.rejected == 1)
        #expect(reads.prefix(5).allSatisfy { $0 == .closed }, "\(reads)")
        #expect(reads.suffix(2).allSatisfy { $0 == .open }, "\(reads)")
    }

    /// Whether a message reads.
    enum Read: Sendable, Equatable {
        /// Decrypted.
        case open
        /// Undecryptable or not tried.
        case closed
    }

    /// How each of `refs` reads.
    static func reads(_ refs: [EncryptedEventRef], in unit: DecryptionUnit) async throws -> [Read] {
        var reads: [Read] = []
        for ref in refs {
            if case .decrypted = try await unit.read(ref) {
                reads.append(.open)
            } else {
                reads.append(.closed)
            }
        }
        return reads
    }
}
