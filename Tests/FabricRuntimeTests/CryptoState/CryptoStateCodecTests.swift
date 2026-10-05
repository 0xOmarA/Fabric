import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The sealed crypto-state codec (EI 1.5, C7, EI 2.3 multi-process 12): every sealed crypto value carries
/// its own codec version, and a row whose version this build does not know is `corruptRow` for that row
/// alone, never a default and never absent.
@Suite(.scratchDirectory)
struct CryptoStateCodecTests {
    /// A session row rewritten with codec version 2 (unknown to this build) reads as
    /// `corruptRow(.sealedFormat)` from a reader snapshot and from the owner's write transaction, while its
    /// neighbour written by this build still decodes to exactly the stored ratchet; the stored plaintext of a
    /// row this build wrote starts with the current codec version, so the version really is per row.
    @Test func cryptoStateCodecVersionedPerRow() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let damaged = try SessionMaterial.make()
        let neighbour = try SessionMaterial.make()
        let damagedID = damaged.session.sessionId
        let neighbourID = neighbour.session.sessionId
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmSessionStore.insertInbound(damaged.session, peer: damaged.peer, in: &txn)
            try OlmSessionStore.insertInbound(neighbour.session, peer: neighbour.peer, in: &txn)
        }
        let originalVersion = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try RawSessionState.rewriteCodecVersion(of: damagedID, to: 2, in: &txn)
        }.value
        let readers = try bound.fixture.readers()

        // Act
        let snapshotRead = await StoreOutcome.of {
            try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
                try OlmSessionStore.session(damagedID, in: snapshot)
            }
        }
        let ownerRead = await StoreOutcome.of {
            try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
                try OlmSessionStore.session(damagedID, in: txn)
            }.value
        }
        let neighbourRead = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try OlmSessionStore.session(neighbourID, in: snapshot)
        }

        // Assert
        let expectedFailure = StoreFailure.corruptRow(
            RowLocation(module: .e2ee, column: "olm_session.state", defect: .sealedFormat))
        #expect(originalVersion == CryptoStateCodec.currentVersion)
        #expect(snapshotRead == .failed(expectedFailure))
        #expect(ownerRead == .failed(expectedFailure))
        guard case .found(let stored) = neighbourRead else {
            Issue.record("the neighbour row did not decode: \(neighbourRead)")
            return
        }
        #expect(stored.sessionId == neighbourID)
        #expect(stored.peer == neighbour.peer)
        #expect(stored.state.serialized().revealedForTest == neighbour.session.serialized().revealedForTest)
    }

    /// A sealed state copied into another session's row fails authentication there, because the associated
    /// data binds the row key: it never decrypts to plausible state.
    @Test func sealedStateMovedToAnotherRowFailsAuthentication() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let source = try SessionMaterial.make()
        let target = try SessionMaterial.make()
        let targetID = target.session.sessionId
        let sourceID = source.session.sessionId
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmSessionStore.insertInbound(source.session, peer: source.peer, in: &txn)
            try OlmSessionStore.insertInbound(target.session, peer: target.peer, in: &txn)
            try txn.execute(RawSessionCopy.copy, Parameters(sourceID.value, targetID.value), effect: .bookkeeping)
        }
        let readers = try bound.fixture.readers()

        // Act
        let moved = await StoreOutcome.of {
            try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
                try OlmSessionStore.session(targetID, in: snapshot)
            }
        }

        // Assert
        #expect(
            moved == .failed(.corruptRow(RowLocation(module: .e2ee, column: "olm_session.state", defect: .sealedAuthenticationFailed))))
    }
}

/// An inbound-style Olm session with a random peer, built from real FabricCrypto state.
struct SessionMaterial: Sendable {
    /// The session.
    let session: OlmSessionState
    /// The peer's identity key.
    let peer: Curve25519PublicKey

    /// A session created towards a fresh peer key and one-time key.
    static func make() throws -> SessionMaterial {
        let ours = try OlmAccountSecrets.generate()
        let peer = try Curve25519PrivateKey.generate()
        let oneTime = try Curve25519PrivateKey.generate()
        let session = try Olm.createOutbound(ours, peerIdentity: peer.publicKey, peerOneTimeKey: oneTime.publicKey)
        return SessionMaterial(session: session, peer: peer.publicKey)
    }
}

/// Copies one session row's sealed state into another row, which no repository offers.
enum RawSessionCopy: StoreStatement {
    /// The copy.
    case copy

    /// Source and target session IDs.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE olm_session SET state = (SELECT state FROM olm_session WHERE session_id = ?1) WHERE session_id = ?2"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Replaces a session row's sealed state, which no repository offers.
enum RawSessionState: StoreStatement {
    /// Replaces one row's sealed state.
    case replace

    /// Sealed bytes and session ID.
    typealias Bindings = Parameters<[UInt8], String>

    /// The SQL.
    var sql: StaticString { "UPDATE olm_session SET state = ?1 WHERE session_id = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }

    /// Unseals a row's state, replaces the codec version byte and seals it again for the same row; returns
    /// the version the row had.
    static func rewriteCodecVersion(
        of id: OlmSessionId, to version: UInt8, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> UInt8 {
        let location = OlmSessionStore.stateLocation(of: id)
        guard let blob = try txn.query(RawStateQuery.read, id.value).first?.blob else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no session to rewrite"))
        }
        var plaintext = try txn.unseal(blob, column: location.column, rowKey: location.rowKey)
        let original = plaintext[0]
        plaintext[0] = version
        let resealed = try txn.seal(plaintext, column: location.column, rowKey: location.rowKey)
        try txn.execute(RawSessionState.replace, Parameters(resealed.bytes, id.value), effect: .bookkeeping)
        return original
    }
}

/// Reads a session row's sealed state as stored.
enum RawStateQuery: StoreQuery {
    /// The read.
    case read

    /// The session ID.
    typealias Bindings = String
    /// The sealed blob.
    typealias Row = SealedCell

    /// The SQL.
    var sql: StaticString { "SELECT state FROM olm_session WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A one-column row holding a sealed blob.
struct SealedCell: SQLRowDecodable, Sendable {
    /// The blob as stored.
    let blob: SealedBlob

    /// Decodes the column.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        blob = try row.sealed(0)
    }
}

/// What an operation that may throw a store failure ended with, comparable in assertions.
enum StoreOutcome<Value: Sendable>: Sendable {
    /// It returned.
    case returned(Value)
    /// It threw this store failure.
    case failed(StoreFailure)
    /// It threw something else.
    case other(String)

    /// Runs `body` and records its outcome.
    static func of(_ body: () async throws -> Value) async -> StoreOutcome<Value> {
        do {
            return .returned(try await body())
        } catch let failure as StoreFailure {
            return .failed(failure)
        } catch {
            return .other(String(describing: error))
        }
    }
}

extension StoreOutcome: Equatable {
    /// Outcomes compare by their failures; returned values never compare equal, so an assertion that expects
    /// a failure fails on any returned value.
    static func == (lhs: StoreOutcome, rhs: StoreOutcome) -> Bool {
        switch (lhs, rhs) {
        case (.failed(let left), .failed(let right)): left == right
        case (.other(let left), .other(let right)): left == right
        case (.returned, _), (.failed, _), (.other, _): false
        }
    }
}
