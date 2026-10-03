import FabricStore
import Foundation

/// The checked-in fixtures of EI's schema modules (`Tests/FabricStoreTests/Fixtures/<module>-v<n>.sqlite`
/// with a `<module>-v<n>.json` sidecar, C7): complete account stores whose named module's tables hold sample
/// rows, sealed under `FixtureSealingKey`, and the values the current build must read back from them.
///
/// They sit beside DC's fixtures in the folder SwiftPM already excludes from `FabricStoreTests`. A fixture is
/// generated only for a version that has none; released fixtures are never rewritten.
enum SchemaFixtureFiles {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The fixtures folder.
    static let folder = repositoryRoot.appending(path: "Tests/FabricStoreTests/Fixtures", directoryHint: .isDirectory)

    /// The environment value that makes the generator write missing fixtures (shared with DC's generator).
    static let generateVariable = "FABRIC_GENERATE_SCHEMA_FIXTURES"

    /// The store file of `module` at `version`.
    static func store(_ module: SchemaModuleID, _ version: SchemaVersion) -> URL {
        folder.appending(path: "\(module.rawValue)-v\(version.value).sqlite")
    }

    /// The sidecar of `module` at `version`.
    static func sidecar(_ module: SchemaModuleID, _ version: SchemaVersion) -> URL {
        folder.appending(path: "\(module.rawValue)-v\(version.value).json")
    }

    /// Whether both files of `module` at `version` exist.
    static func exists(_ module: SchemaModuleID, _ version: SchemaVersion) -> Bool {
        FileManager.default.fileExists(atPath: store(module, version).path(percentEncoded: false))
            && FileManager.default.fileExists(atPath: sidecar(module, version).path(percentEncoded: false))
    }
}

/// What the `e2ee` fixture holds and what decrypting it must yield. Ciphertexts were produced by vodozemac
/// 0.10 at generation time (EI 4.1 level L2), so a pass means the migrated store's sealed sessions decrypt
/// what an independent implementation encrypted for them.
struct E2EEFixtureSidecar: Codable, Equatable {
    /// The label the sealing key derives from.
    let sealingKeyLabel: String
    /// The Olm account.
    let account: AccountSample
    /// An Olm session established with a vodozemac account, and a reply vodozemac encrypted over it.
    let olm: OlmSample
    /// An inbound Megolm session from a vodozemac group session, and a message vodozemac encrypted with it.
    let megolm: MegolmSample
    /// An outbound Megolm session that has encrypted one message.
    let outbound: OutboundSample
    /// The stored pre-keys.
    let preKeys: [PreKeySample]
    /// The stored private key.
    let privateKey: PrivateKeySample
    /// The custody watermark after seeding.
    let watermark: UInt64

    /// The Olm account sample.
    struct AccountSample: Codable, Equatable {
        /// The identity public key, Base64.
        let identityKey: String
        /// The signed device keys bytes, as text.
        let deviceKeys: String
    }

    /// The Olm sample.
    struct OlmSample: Codable, Equatable {
        /// The session ID.
        let sessionId: String
        /// The vodozemac peer's identity key, Base64.
        let peerIdentity: String
        /// The reply's wire type.
        let type: Int
        /// The reply's Base64 body.
        let body: String
        /// The reply's plaintext, Base64.
        let plaintext: String
    }

    /// The inbound Megolm sample.
    struct MegolmSample: Codable, Equatable {
        /// The session ID.
        let sessionId: String
        /// The message's Base64 bytes.
        let body: String
        /// The message's plaintext, Base64.
        let plaintext: String
    }

    /// The outbound Megolm sample.
    struct OutboundSample: Codable, Equatable {
        /// The room.
        let roomId: String
        /// The session ID.
        let sessionId: String
        /// The next message index.
        let nextIndex: UInt32
        /// Messages encrypted.
        let messages: Int64
    }

    /// One pre-key sample.
    struct PreKeySample: Codable, Equatable {
        /// The key ID.
        let keyId: String
        /// The `PreKeyKind` code.
        let kind: Int64
        /// The public key, Base64.
        let publicKey: String
    }

    /// The private key sample.
    struct PrivateKeySample: Codable, Equatable {
        /// The `PrivateKeyUsage` code.
        let usage: Int64
        /// The 32 secret bytes, Base64 (a test key).
        let secret: String
        /// The stored public key bytes, Base64.
        let publicKey: String
    }
}

/// What the `account` fixture holds.
struct AccountFixtureSidecar: Codable, Equatable {
    /// The label the sealing key derives from.
    let sealingKeyLabel: String
    /// The sealed access token's text.
    let accessToken: String
    /// The sealed refresh token's text.
    let refreshToken: String
    /// The credential generation.
    let generation: Int64
    /// The custody watermark.
    let watermark: UInt64
    /// The commit that last advanced it.
    let watermarkCommit: Int64
    /// The `IdentityGateState` code.
    let gate: Int64
    /// The bootstrap rows as `[item, state]` codes.
    let bootstrap: [[Int64]]
}
