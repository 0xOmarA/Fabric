package import FabricCore
internal import FabricJSON
internal import Foundation

/// The deep-history account of the search coverage measurement (`docs/research/search-coverage.md`): a tuwunel database
/// seeded once per machine by `Tests/Peers/seed/seed_search_coverage.py` with conversations that hold far more history
/// than a first sign-in downloads, in a company's long-tailed shape (two busy channels of 3,000 messages, quieter ones of
/// 600 and 120, direct conversations of 150, and encrypted channels of 500 events whose keys no device holds).
///
/// Cached by `SeedCache` as `.tools/templates/search-coverage-<digest>/`, the digest naming the script and the
/// acceptance helpers it runs (`LargeAccount.acceptanceRowsFill`). Each run starts a server from an APFS clone of the
/// cached database, where the seeded users' tokens are still valid.
///
/// ```swift
/// let account = try await SearchCoverageAccount.prepare(suite: "system")
/// try await OwnedServerProcessRig.with(variant: account.variant) { rig in ... }
/// let total = account.rooms.map(\.messages).reduce(0, +)
/// ```
package struct SearchCoverageAccount: Sendable {
    /// The variant whose instances start from the cached database.
    package let variant: InstanceVariant
    /// The users and rooms, in `LargeAccountManifest`'s shape.
    package let manifest: LargeAccountManifest
    /// Every room with the history the seed wrote into it.
    package let rooms: [SeededRoomHistory]

    /// The cached account, seeded first when this machine has none for the current script.
    package static func prepare(suite: String) async throws(HarnessFailure) -> SearchCoverageAccount {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/seed_search_coverage.py", directoryHint: .notDirectory)
        let cache = try await SeedCache.folder(
            named: "search-coverage", script: script, namedAlsoBy: LargeAccount.acceptanceRowsFill(environment), environment: environment)
        let bytes = try SeedCache.manifest(in: cache, name: "search-coverage")
        let database = cache.appending(path: "db", directoryHint: .isDirectory)
        return SearchCoverageAccount(
            variant: InstanceVariant(suite: suite, configuration: .init(database: .prebuilt(database))),
            manifest: try LargeAccountManifest.read(bytes), rooms: try SeededRoomHistory.read(bytes))
    }
}

/// One room of the coverage account and the history the seed wrote into it.
package struct SeededRoomHistory: Sendable, Equatable {
    /// What kind of conversation it is.
    package enum Kind: String, Sendable, Equatable {
        /// An unencrypted channel.
        case channel
        /// An unencrypted direct conversation of the account and its peer.
        case direct
        /// An encrypted channel whose events no device can decrypt.
        case encrypted
    }

    /// The room.
    package let room: RoomId
    /// Its kind.
    package let kind: Kind
    /// The messages the seed sent, oldest first; each body starts with `cov<index>x<n>`.
    package let messages: Int
    /// The number in the room's tokens.
    package let index: Int

    /// The `coverage` list of the manifest's bytes.
    static func read(_ bytes: Data) throws(HarnessFailure) -> [SeededRoomHistory] {
        do throws(JSONDecodingError) {
            let root: JSONView
            do {
                root = try JSONDocument.parse(Array(bytes)).root
            } catch {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "search-coverage manifest is JSON")))
            }
            return try root.member("coverage").elements().map { entry throws(JSONDecodingError) in
                guard let kind = Kind(rawValue: try entry.decode(String.self, at: "kind")) else {
                    throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "search-coverage room kind is known")))
                }
                return SeededRoomHistory(
                    room: try entry.decode(RoomId.self, at: "room"), kind: kind, messages: try entry.decode(Int.self, at: "messages"),
                    index: try entry.decode(Int.self, at: "index"))
            }
        } catch {
            throw .malformed(what: "search-coverage manifest", reason: "\(error)")
        }
    }
}
