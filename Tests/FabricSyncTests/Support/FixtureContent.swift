import FabricCore
import FabricStore
import FabricSync
import Foundation

/// The content of the checked-in schema fixtures (`Tests/FabricStoreTests/Fixtures/<module>-v<n>.sqlite`,
/// DC 2.6): what the generator writes into each module's tables, and what readers of the current build must
/// read back after migrating the fixture to head.
///
/// Every fixture is a complete account store with all of DC's modules; the named module's tables hold the
/// sample rows (interning rows come along wherever the samples refer to them). A fixture is regenerated only
/// for a version that has not been released; released fixtures are never rewritten.
enum FixtureContent {
    /// The rooms of the samples.
    static let rooms = ["!alpha:fixture.example", "!beta:fixture.example"]
    /// The users of the samples.
    static let users = ["@alice:fixture.example", "@bob:fixture.example"]
    /// The events of the samples with their container room index.
    static let events: [FixtureEvent] = [
        FixtureEvent(id: "$a1", room: 0), FixtureEvent(id: "$a2", room: 0), FixtureEvent(id: "$b1", room: 1),
    ]
    /// The sync token of the sample stream position.
    static let token = "s72_fixture"
    /// The continuity epoch of the sample stream position.
    static let continuityEpoch: Int64 = 3
    /// The filter digest of the sample stream position.
    static let filterDigest = [UInt8](repeating: 0xAB, count: 32)
    /// The running sample data job.
    static let job = DataMigrationJobID("fixture.pending")
    /// The stamp of the inbox fixture's command (inbox version 2): written 2026-11-15 00:00 UTC, 5,000 s into a boot, by
    /// build `0909…`.
    static let inboxStamp = InboxStamp(
        wall: 1_794_700_800_000, boot: Array(repeating: 0x0B, count: 16), continuous: 5_000_000, build: Array(repeating: 0x09, count: 16))
    /// The command of the inbox fixture.
    static let commandID = try! CommandID(bytes: Array(0..<16))
    /// The blind token of the sample search document.
    static let searchToken = "tokalpha"
    /// The fixtures whose `room_unread` rows are the unread counts' own, so the migration's audit counts unread for
    /// them: `sync-v5`, whose `!alpha` holds a main timeline the counts read (Bob's message after a gap that follows
    /// Alice's own message) and its rows as a version-5 build stores them, with the `gap` flag and no oldest gap
    /// (DC 11.4, CR-W13-75). The other fixtures' timeline rows are literal samples no projection wrote.
    static let countedFixtures = ["sync-v5"]
    /// The account whose counts `countedFixtures` hold.
    static let account = try! UserId("@alice:fixture.example")

    /// The modules that have fixtures, with the version this build is at: the account-store modules and the
    /// inbox.
    static var modules: [FixtureModule] {
        accountModules.map { FixtureModule(id: $0.id, current: $0.currentVersion, file: .accountStore) }
            + [FixtureModule(id: InboxModule.id, current: InboxModule.currentVersion, file: .inbox)]
    }

    /// The account-store modules in creation order, `core` first.
    static let accountModules: [any SchemaModule.Type] = [CoreModule.self] + AccountSchema.dataCoreModules

    /// The fixture file of `module` at `version`.
    static func url(_ module: SchemaModuleID, _ version: SchemaVersion) -> URL {
        Repository.fixtures.appending(path: "\(module.rawValue)-v\(version.value).sqlite")
    }
}

/// One sample event.
struct FixtureEvent: Sendable {
    /// The event ID.
    let id: String
    /// The index of its container room in `FixtureContent.rooms`.
    let room: Int
}

/// A module with fixtures.
struct FixtureModule: Sendable {
    /// The module.
    let id: SchemaModuleID
    /// This build's version of it.
    let current: SchemaVersion
    /// The file it lives in.
    let file: FixtureFile
}

/// Which database a module's fixture is.
enum FixtureFile: Sendable {
    /// The account store.
    case accountStore
    /// The command inbox.
    case inbox
}

/// Identifiers from the fixtures' fixed texts, failing as a store invariant inside transactions.
enum FixtureIDs {
    /// A room ID.
    static func room(_ text: String) throws(StoreFailure) -> RoomId {
        do {
            return try RoomId(text)
        } catch {
            throw invalid(text)
        }
    }

    /// A user ID.
    static func user(_ text: String) throws(StoreFailure) -> UserId {
        do {
            return try UserId(text)
        } catch {
            throw invalid(text)
        }
    }

    /// An event ID.
    static func event(_ text: String) throws(StoreFailure) -> EventId {
        do {
            return try EventId(text)
        } catch {
            throw invalid(text)
        }
    }

    /// The failure for a fixed text that is not an identifier.
    private static func invalid(_ text: String) -> StoreFailure {
        .constraint(ConstraintName(kind: .storeInvariant, detail: "fixture identifier \(text)"))
    }
}
