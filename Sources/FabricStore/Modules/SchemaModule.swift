package import FabricCore

/// A versioned set of tables owned by one subsystem (backbone 3.8, DC 2.6).
///
/// Every Fabric database carries a `schema_module` row per module with its version and the lowest builds
/// allowed to read and to write its tables. A build creates new files at `currentVersion` with `creation` and
/// brings older files forward one `steps` entry per transaction; it never runs a step from a version it does
/// not know. `AccountRuntime` (PN) registers the modules of each file kind as a `SchemaModuleSet`.
///
/// ```swift
/// enum InboxModule: SchemaModule {
///     static let id = SchemaModuleID.inbox
///     static let currentVersion = SchemaVersion.first
///     static let minReaderBuild = BuildFloor.anyBuild
///     static let minWriterBuild = BuildFloor.anyBuild
///     static let creation: [StaticString] = ["CREATE TABLE command (...) STRICT"]
///     static let steps: [MigrationStep] = []
/// }
/// ```
package protocol SchemaModule: Sendable {
    /// Stable identifier persisted in `schema_module.module`.
    static var id: SchemaModuleID { get }
    /// The version this build creates and writes.
    static var currentVersion: SchemaVersion { get }
    /// The lowest build allowed to read this module's tables at `currentVersion`.
    static var minReaderBuild: BuildFloor { get }
    /// The lowest build allowed to write this module's tables at `currentVersion`; raised only when an older
    /// writer's rows would be wrong, never for additions (backbone 3.8).
    static var minWriterBuild: BuildFloor { get }
    /// DDL for a new file at `currentVersion`, one statement per element.
    static var creation: [StaticString] { get }
    /// One step per version: `steps[n]` migrates from version n + 1 to n + 2.
    static var steps: [MigrationStep] { get }
    /// The modules whose tables this module's statements read or write, which a set must register before it
    /// (`SchemaModuleSet` refuses it otherwise): a file without them would fail at the first such statement, long after
    /// it was created, as `no such table`.
    static var requires: [SchemaModuleID] { get }
}

extension SchemaModule {
    /// None: the module's statements touch only its own tables and `core`'s.
    package static var requires: [SchemaModuleID] { [] }
}

/// The identifier of a schema module, persisted in `schema_module.module`.
package struct SchemaModuleID: Sendable, Hashable, CustomStringConvertible {
    /// The identifier text, such as `core` or `sync`.
    package let rawValue: String

    /// A module identifier.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// FabricStore's own tables of the account store (backbone 3.2).
    package static let core = SchemaModuleID("core")
    /// The command inbox (backbone 4.2).
    package static let inbox = SchemaModuleID("inbox")

    /// The identifier itself; module names are Fabric constants and log `.public`.
    package var description: String { rawValue }
}

/// A schema module version: a positive integer that only grows.
package struct SchemaVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The version number.
    package let value: Int64

    /// Validates a version read from storage or declared by a module.
    package init(_ value: Int64) throws(SchemaVersionError) {
        guard value >= 1 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// The version every module starts at.
    package static let first = SchemaVersion(validated: 1)
    /// The version after a module's first migration step (CR-W12-30: `e2ee` reached it first).
    package static let second = SchemaVersion(validated: 2)
    /// The version after a module's second migration step (`sync` reached it first: held rooms, user tags and the
    /// room-list sort key with the tag order).
    package static let third = SchemaVersion(validated: 3)
    /// The version after a module's third migration step (`sync` reached it first: the status message of the user's
    /// presence choice).
    package static let fourth = SchemaVersion(validated: 4)
    /// The version after a module's fourth migration step (`sync` reached it first: the accepted third-party invitation
    /// tokens of DC 9.9).
    package static let fifth = SchemaVersion(validated: 5)
    /// The version after a module's fifth migration step (`sync` reached it first: the indexes that let the room list
    /// and the unread counts read only the rooms a commit changes).
    package static let sixth = SchemaVersion(validated: 6)
    /// The version after a module's sixth migration step (`sync` reached it first: the index of the user's own member
    /// events, built in a step of its own because it reads every event once).
    package static let seventh = SchemaVersion(validated: 7)
    /// The version after a module's seventh migration step (`sync` reached it first: agent access's arrival journal,
    /// AA 8.2).
    package static let eighth = SchemaVersion(validated: 8)
    /// The version after a module's eighth migration step (`sync` reached it first: the refusals of the account's
    /// requests to join, DC 9.1).
    package static let ninth = SchemaVersion(validated: 9)
    /// The version after a module's ninth migration step (`sync` reached it first: when the account stopped ignoring a
    /// user, DC 9.9).
    package static let tenth = SchemaVersion(validated: 10)
    /// The version after a module's tenth migration step (`sync` reached it first: the rooms expected encrypted before
    /// their encryption event is seen, DC 9.4).
    package static let eleventh = SchemaVersion(validated: 11)
    /// The version after a module's eleventh migration step (`sync` reached it first: display names compared by their
    /// look-alike key, hostile-input A8).
    package static let twelfth = SchemaVersion(validated: 12)
    /// The version after a module's twelfth migration step (`sync` reached it first: the outgoing kinds of a poll's
    /// response and end, DC 12.1).
    package static let thirteenth = SchemaVersion(validated: 13)
    /// The version after a module's thirteenth migration step (`sync` reached it first: invitations stored before their
    /// title and picture followed the inviter rules are summarised again, hostile-input A6).
    package static let fourteenth = SchemaVersion(validated: 14)
    /// The version after a module's fourteenth migration step (`sync` reached it first: what a redacted event's relation
    /// was, `redacted_relation`, DC 8.2).
    package static let fifteenth = SchemaVersion(validated: 15)
    /// The version after a module's fifteenth migration step (`sync` reached it first: the index of a room's events by
    /// sender, so where a conversation's unread messages start is one indexed read, R10).
    package static let sixteenth = SchemaVersion(validated: 16)

    /// The version after a module's sixteenth migration step. The sync module adds the two not-sent reasons for refused
    /// or kept unencrypted messages (DC 9.4). The e2ee module tracks delivery of answers to key and secret requests.
    package static let seventeenth = SchemaVersion(validated: 17)

    /// The sync version that adds this Mac's own emoji uses.
    package static let eighteenth = SchemaVersion(validated: 18)
    /// The version adding the indexed sidebar order to sync.
    package static let nineteenth = SchemaVersion(validated: 19)
    /// The sync version indexing the live events that can affect calls.
    package static let twentieth = SchemaVersion(validated: 20)

    /// The version before this one (the first version for the first), which a module's newest step upgrades from.
    package var previous: SchemaVersion {
        SchemaVersion(validated: max(value - 1, 1))
    }

    /// The version after this one.
    ///
    /// Throws `exhausted` at `Int64.max` instead of trapping. Versions grow by one per migration step, so only
    /// a corrupted catalog row or a broken module declaration can reach it.
    package func next() throws(SchemaVersionError) -> SchemaVersion {
        let sum = value.addingReportingOverflow(1)
        guard !sum.overflow else {
            throw .exhausted(value)
        }
        return SchemaVersion(validated: sum.partialValue)
    }

    /// Orders by number.
    package static func < (lhs: SchemaVersion, rhs: SchemaVersion) -> Bool { lhs.value < rhs.value }

    /// The decimal number.
    package var description: String { String(value) }

    /// Wraps a value known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// The lowest build allowed to read or write a module's tables (`min_reader_build`, `min_writer_build`).
///
/// Persisted as an integer where 0 encodes `anyBuild`, the value backbone 3.8 pins for the inbox's writers;
/// build numbers themselves are positive, so the encoding is unambiguous.
package enum BuildFloor: Sendable, Hashable {
    /// Every build qualifies.
    case anyBuild
    /// Builds at or above this number qualify.
    case atLeast(BuildNumber)

    /// Whether `build` qualifies.
    package func admits(_ build: BuildNumber) -> Bool {
        switch self {
        case .anyBuild: true
        case .atLeast(let floor): build >= floor
        }
    }

    /// The persisted integer.
    var storedValue: Int64 {
        switch self {
        case .anyBuild: 0
        case .atLeast(let floor): floor.value
        }
    }

    /// Decodes a persisted integer; a negative value is not a floor.
    init(storedValue: Int64) throws(SchemaVersionError) {
        switch storedValue {
        case 0:
            self = .anyBuild
        case 1...:
            do {
                self = .atLeast(try BuildNumber(storedValue))
            } catch {
                throw .notPositive(storedValue)
            }
        default:
            throw .notPositive(storedValue)
        }
    }
}

/// One transactional schema step; must finish under 100 ms on a 100,000-event store (backbone 3.8).
package struct MigrationStep: Sendable {
    /// The version this step starts from.
    package let from: SchemaVersion
    /// DDL and small DML run in one transaction together with the version update.
    package let statements: [StaticString]
    /// Whether a data transform too large for one step follows, run after the first frame as a resumable job.
    package let followUp: MigrationFollowUp

    /// A step from `from` to the next version.
    package init(from: SchemaVersion, statements: [StaticString], followUp: MigrationFollowUp) {
        self.from = from
        self.statements = statements
        self.followUp = followUp
    }
}

/// What follows a schema step (DC 2.6).
package enum MigrationFollowUp: Sendable, Equatable {
    /// The step is complete in itself.
    case schemaOnly
    /// A resumable data job runs after the first frame.
    case dataJob(DataMigrationJobID)
}

/// The identifier of a resumable data migration job (`migration_job.job_id`, DC 2.6).
package struct DataMigrationJobID: Sendable, Hashable {
    /// The job name.
    package let rawValue: String

    /// A job identifier.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Why a schema version or build floor was refused.
package enum SchemaVersionError: Error, Sendable, Equatable {
    /// Versions and build numbers are positive.
    case notPositive(Int64)
    /// The version is the largest representable one, so it has no successor.
    case exhausted(Int64)
}
