package import FabricCore
internal import FabricJSON
internal import Foundation

/// The large account of ES-B18 and ES-B19 (ES 1.13.1 `seeded(.largeAccount)`): a tuwunel database with 300 users and
/// 3,000 rooms, 200 of them encrypted with 300 members, and a recent message in every room.
///
/// The database is built once per machine by `Tests/Peers/seed/seed_large_account.py` against a server started from the
/// plain template, and cached as `.tools/templates/large-account-<SHA-256 of the script>/` (`db/` and the script's
/// `manifest.json`), so a changed script builds a new template and an unchanged one costs a clone. Each run starts a
/// server from an APFS clone of the cached database (`DatabaseSource.prebuilt`), where the seeded users' tokens are
/// still valid.
///
/// ```swift
/// let large = try await LargeAccount.prepare(suite: "system")
/// let instance = try await TuwunelInstance.start(large.variant)
/// let main = large.manifest.main
/// ```
package struct LargeAccount: Sendable {
    /// The variant whose instances start from the cached database.
    package let variant: InstanceVariant
    /// What the seed made.
    package let manifest: LargeAccountManifest

    /// The cached template, built first when this machine has none for the current script.
    package static func prepare(suite: String) async throws(HarnessFailure) -> LargeAccount {
        try await prepare(suite: suite, arguments: [])
    }

    /// The account of `shape` on tuwunel, the same users, rooms and messages as `SynapseLargeAccount.prepare(shape)`
    /// seeds into Synapse, so a measurement compares the two servers on one account; built first when this machine has
    /// none for the current script and shape.
    package static func prepare(suite: String, shape: SynapseLargeAccount.Shape) async throws(HarnessFailure) -> LargeAccount {
        try await prepare(suite: suite, arguments: shape.arguments)
    }

    /// The large account of acceptance rows I1 to I3 on tuwunel (`Tests/Peers/seed/seed_rows_i_account.py`, which calls
    /// the rows' own `fill` in `scripts/acceptance/large_account.py`), the same account `SynapseLargeAccount.prepareAcceptanceRows()` seeds into Synapse.
    package static func prepareAcceptanceRows(suite: String) async throws(HarnessFailure) -> LargeAccount {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/seed_rows_i_account.py", directoryHint: .notDirectory)
        let cache = try await SeedCache.folder(
            named: "rows-i-account", script: script, namedAlsoBy: acceptanceRowsFill(environment), environment: environment)
        let manifest = try LargeAccountManifest.read(try SeedCache.manifest(in: cache, name: "rows-i-account"))
        let database = cache.appending(path: "db", directoryHint: .isDirectory)
        return LargeAccount(variant: InstanceVariant(suite: suite, configuration: .init(database: .prebuilt(database))), manifest: manifest)
    }

    /// The files that make the acceptance rows' account: `fill`'s module and the `matrix` client it registers and sends
    /// through. A change to either seeds a new one.
    static func acceptanceRowsFill(_ environment: HarnessEnvironment) -> [URL] {
        ["large_account.py", "matrix.py"].map {
            environment.repositoryRoot.appending(path: "scripts/acceptance/\($0)", directoryHint: .notDirectory)
        }
    }

    /// The template the seed script builds with `arguments`.
    private static func prepare(suite: String, arguments: [String]) async throws(HarnessFailure) -> LargeAccount {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/seed_large_account.py", directoryHint: .notDirectory)
        let cache = try await SeedCache.folder(named: "large-account", script: script, arguments: arguments, environment: environment)
        let manifest = try LargeAccountManifest.read(try SeedCache.manifest(in: cache, name: "large-account"))
        let database = cache.appending(path: "db", directoryHint: .isDirectory)
        return LargeAccount(variant: InstanceVariant(suite: suite, configuration: .init(database: .prebuilt(database))), manifest: manifest)
    }
}

/// The users and rooms the seed made, as its manifest lists them.
package struct LargeAccountManifest: Sendable, Equatable {
    /// Every seeded user, the account under test first.
    package let users: [TestAccount]
    /// The account under test: a member of every room.
    package let main: TestAccount
    /// The counterpart of the measured traffic: a member of every encrypted room and of the direct rooms.
    package let peer: TestAccount
    /// The encrypted rooms, joined by every user.
    package let encryptedRooms: [RoomId]
    /// The small unencrypted rooms of the account and two other users.
    package let smallRooms: [RoomId]
    /// The two other members of each small room, in the order of `smallRooms`.
    package let smallRoomMembers: [[TestAccount]]
    /// The unencrypted rooms of the account and `peer` alone.
    package let directRooms: [RoomId]

    /// Every room of the account.
    package var rooms: [RoomId] {
        encryptedRooms + smallRooms + directRooms
    }

    /// Reads the manifest the seed script wrote, from its bytes.
    static func read(_ bytes: Data) throws(HarnessFailure) -> LargeAccountManifest {
        do throws(JSONDecodingError) {
            let root: JSONView
            do {
                root = try JSONDocument.parse(Array(bytes)).root
            } catch {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "large-account manifest is JSON")))
            }
            let users = try root.member("users").elements().map { user throws(JSONDecodingError) in
                TestAccount(
                    userID: try user.decode(UserId.self, at: "user_id"), deviceID: try user.decode(DeviceId.self, at: "device_id"),
                    accessToken: try user.decode(String.self, at: "access_token"), password: try user.decode(String.self, at: "password"))
            }
            let main = try root.decode(Int.self, at: "main")
            let peer = try root.decode(Int.self, at: "peer")
            guard users.indices.contains(main), users.indices.contains(peer) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "large-account manifest names its users")))
            }
            let smallRooms = try root.decode([RoomId].self, at: "small_rooms")
            let pairs = try root.decode([[Int]].self, at: "small_room_members")
            guard pairs.count == smallRooms.count, pairs.allSatisfy({ pair in pair.allSatisfy { users.indices.contains($0) } }) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "large-account manifest names the small rooms' members")))
            }
            return LargeAccountManifest(
                users: users, main: users[main], peer: users[peer], encryptedRooms: try root.decode([RoomId].self, at: "encrypted_rooms"),
                smallRooms: smallRooms, smallRoomMembers: pairs.map { pair in pair.map { users[$0] } },
                directRooms: try root.decode([RoomId].self, at: "direct_rooms"))
        } catch {
            throw .malformed(what: "large-account manifest", reason: "\(error)")
        }
    }
}
