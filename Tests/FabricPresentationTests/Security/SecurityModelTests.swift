import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Testing

/// The security overview over EI's trust reader and DC's account data (ES 1.8.11; EI 1.23, 1.28): nothing is
/// claimed before the data is loaded, and recovery reads configured once the default key and its description exist.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SecurityModelTests {
    /// Before the stream carries a token the overview says "loading" for the identity and "not loaded" for recovery;
    /// once the stream streams and the account data names a described default key, the same model shows recovery
    /// configured without being rebuilt.
    @Test func recoveryIsNotClaimedBeforeAccountDataLoadsAndReadsConfiguredAfter() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { security.statistics.applications == 1 }
        let before = security.overview

        // Act
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SecurityPositionWrite.streaming, NoBindings(), effect: .bookkeeping)
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.secret_storage.default_key", Array(#"{"key":"k1"}"#.utf8)),
                effect: .changes([.accountData: [.account]]))
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.secret_storage.key.k1", Array(#"{"algorithm":"m.secret_storage.v1.aes-hmac-sha2"}"#.utf8)),
                effect: .changes([.accountData: [.account]]))
        }
        await frames.run { security.statistics.applications == 2 }

        // Assert
        #expect(before?.identity == .loading)
        #expect(before?.recovery == .notLoaded)
        #expect(before?.flows == [])
        #expect(security.overview?.recovery == .loaded(.configured))
        await store.release()
    }
}

/// The overview shown, if loaded.
extension SecurityModel {
    /// The loaded overview.
    var overview: SecurityOverview? {
        if case .loaded(let overview) = content { overview } else { nil }
    }
}

/// The `sync_position` row of a stream with a token, as the final segment of a sync batch writes it.
enum SecurityPositionWrite: StoreStatement {
    /// A streaming position.
    case streaming

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, 2, 's1', 1, x'00')"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One global account-data document, as a sync batch stores it.
enum SecurityAccountDataWrite: StoreStatement {
    /// A global document.
    case global

    /// The type and the content.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 1)"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
