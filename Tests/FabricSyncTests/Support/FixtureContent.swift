import FabricCore
import FabricStore
import FabricSync
import Foundation

/// Fixed samples in the archived account stores.
enum FixtureContent {
    static let rooms = ["!alpha:fixture.example", "!beta:fixture.example"]
    static let users = ["@alice:fixture.example", "@bob:fixture.example"]
    /// The events of the samples with their container room index.
    static let events: [FixtureEvent] = [
        FixtureEvent(id: "$a1", room: 0), FixtureEvent(id: "$a2", room: 0), FixtureEvent(id: "$b1", room: 1),
    ]
    /// The running sample data job.
    static let job = DataMigrationJobID("fixture.pending")
    /// The stamp of the inbox fixture's command (inbox version 2): written 2026-11-15 00:00 UTC, 5,000 s into a boot, by
    /// build `0909…`.
    static let inboxStamp = InboxStamp(
        wall: 1_794_700_800_000, boot: Array(repeating: 0x0B, count: 16), continuous: 5_000_000, build: Array(repeating: 0x09, count: 16))
    /// The command of the inbox fixture.
    static let commandID = try! CommandID(bytes: Array(0..<16))
    /// The user named by the stored unread counts in sync-v5.
    static let account = try! UserId("@alice:fixture.example")

    /// The fixture file of `module` at `version`.
    static func url(_ module: SchemaModuleID, _ version: SchemaVersion) -> URL {
        Repository.fixtures.appending(path: "\(module.rawValue)-v\(version.value).sqlite")
    }
}

/// One sample event.
struct FixtureEvent: Sendable {
    let id: String
    /// The index of its container room in `FixtureContent.rooms`.
    let room: Int
}

/// Identifiers from the fixtures' fixed texts, failing as a store invariant inside transactions.
enum FixtureIDs {
    static func room(_ text: String) throws(StoreFailure) -> RoomId {
        do {
            return try RoomId(text)
        } catch {
            throw invalid(text)
        }
    }

    static func user(_ text: String) throws(StoreFailure) -> UserId {
        do {
            return try UserId(text)
        } catch {
            throw invalid(text)
        }
    }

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
