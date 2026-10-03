import FabricCore
import FabricStore

/// A one-table module for the shared databases the tests open (registry, agent and UI stores).
enum NoteModule: SchemaModule {
    /// `note`.
    static let id = SchemaModuleID("note")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The note table.
    static let creation: [StaticString] = ["CREATE TABLE note (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT"]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// The note module at version 2 as a newer build ships it, with its writers raised to build 9: older builds'
/// rows would be wrong under version 2 (backbone 3.8).
enum NoteModuleRaisedWriters: SchemaModule {
    /// `note`.
    static let id = SchemaModuleID("note")
    /// Version 2.
    static let currentVersion = ProbeVersions.two
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Build 9 and later write it.
    static let minWriterBuild = BuildFloor.atLeast(Builds.newer)
    /// The note table at version 2.
    static let creation: [StaticString] =
        NoteModule.creation + ["ALTER TABLE note ADD COLUMN flavour INTEGER NOT NULL DEFAULT 1"]
    /// The step from version 1.
    static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first, statements: ["ALTER TABLE note ADD COLUMN flavour INTEGER NOT NULL DEFAULT 1"],
            followUp: .schemaOnly)
    ]
}

/// The inbox module at version 2 as a newer build ships it: an added column whose default means "written
/// by an older build" (backbone 3.8), writers still pinned at every build.
enum InboxModuleV2: SchemaModule {
    /// `inbox`.
    static let id = SchemaModuleID.inbox
    /// Version 2.
    static let currentVersion = ProbeVersions.two
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Pinned.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The command table at version 2.
    static let creation: [StaticString] =
        InboxModule.creation + ["ALTER TABLE command ADD COLUMN urgency INTEGER NOT NULL DEFAULT 0"]
    /// The step from version 1.
    static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first, statements: ["ALTER TABLE command ADD COLUMN urgency INTEGER NOT NULL DEFAULT 0"],
            followUp: .schemaOnly)
    ]
}

/// Build numbers the version-skew tests play.
enum Builds {
    /// An older build.
    static let older = buildNumber(4)
    /// A newer build.
    static let newer = buildNumber(9)

    /// A build number known to be valid.
    private static func buildNumber(_ value: Int64) -> BuildNumber {
        guard let build = try? BuildNumber(value) else {
            preconditionFailure("test build numbers are positive")
        }
        return build
    }
}

/// Inserts a note.
enum NoteInsert: StoreStatement {
    /// The insert.
    case body

    /// The body.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "INSERT INTO note (body) VALUES (?)" }
    /// The note module.
    var module: SchemaModuleID { NoteModule.id }
}

/// Reads notes.
enum NoteBodies: StoreQuery {
    /// Every body in order.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A body.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT body FROM note ORDER BY id" }
    /// The note module.
    var module: SchemaModuleID { NoteModule.id }
}
