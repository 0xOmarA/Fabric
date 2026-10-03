package import FabricCore

/// Every storage failure, classified once at the FabricSQLite boundary (backbone 5.2).
///
/// Each case has one fixed policy, given by `failureClass(under:)` and the table of backbone 5.2: nothing is
/// retried, ignored or deleted by the call site's own judgement, and no failure is ever read as an absent row
/// (C15, C26). `StoreFailure(_:)` in `SQLiteFailureMapping.swift` is the only place a SQLite result code
/// becomes one of these cases.
package enum StoreFailure: Error, Sendable, Equatable {
    /// The stored generation differs from this writer's.
    case fenced(expected: OwnershipGeneration, found: OwnershipGeneration)
    /// The stored sync position is not the one the batch was requested from.
    case positionMoved
    /// SQLITE_FULL or ENOSPC.
    case diskFull
    /// SQLITE_IOERR_* with the extended code.
    case io(code: Int32)
    /// SQLITE_BUSY or SQLITE_LOCKED after busy_timeout.
    case busy
    /// Database-level corruption (SQLITE_CORRUPT, SQLITE_NOTADB).
    case corrupt
    /// One row is unreadable: unknown enum code, failed sealed-blob authentication, undecodable JSON.
    case corruptRow(RowLocation)
    /// A derived table failed its integrity check.
    case corruptProjection(ProjectionName)
    /// A schema module is newer than this build.
    case schemaTooNew(SchemaVersion)
    /// The sealing key is not available now.
    case sealingKeyUnavailable(Unavailability)
    /// A constraint failed: a Fabric bug.
    case constraint(ConstraintName)
    /// A projection marked an input of an earlier stage: a Fabric bug.
    case projectionOrder(ProjectionName)
}

extension StoreFailure {
    /// The failure class of backbone 5.2 for a failure in a file with the given corruption policy.
    ///
    /// Only `corrupt` depends on the file: it is fatal where the file is salvaged read-only and transient
    /// where the file is recreated (backbone 2.4, attack R2-INTEGRITY-05).
    package func failureClass(under policy: CorruptionPolicy) -> FailureClass {
        switch self {
        case .fenced: .ownershipLost
        case .positionMoved, .corruptRow, .constraint, .projectionOrder: .localFault
        case .diskFull: .storageFull
        case .io, .busy, .corruptProjection, .sealingKeyUnavailable: .storageTransient
        case .schemaTooNew: .storageFatal
        case .corrupt:
            switch policy {
            case .salvageReadOnly: .storageFatal
            case .recreate: .storageTransient
            }
        }
    }

    /// Whether the failure leaves every savepoint and rolls back the whole transaction (backbone 2.7).
    ///
    /// `fenced`, `diskFull`, `io` and `corrupt` are failures of the transaction or the file, never of one
    /// room's data, so a room savepoint must not absorb them.
    package var scope: StoreFailureScope {
        switch self {
        case .fenced, .diskFull, .io, .corrupt: .wholeTransaction
        case .positionMoved, .busy, .corruptRow, .corruptProjection, .schemaTooNew, .sealingKeyUnavailable,
            .constraint, .projectionOrder:
            .isolatable
        }
    }
}

/// How far a failure reaches inside one transaction (backbone 2.7).
package enum StoreFailureScope: Sendable, Equatable {
    /// The failure propagates out of every savepoint; the whole transaction rolls back.
    case wholeTransaction
    /// A savepoint around one room's work may roll back and continue (quarantine).
    case isolatable
}

/// Where an unreadable row was found (`StoreFailure.corruptRow`).
package struct RowLocation: Sendable, Hashable {
    /// The schema module whose statement read the row.
    package let module: SchemaModuleID
    /// The column (as the statement names it) or sealed column that failed.
    package let column: String
    /// What was wrong with the value.
    package let defect: RowDefect

    /// A location from its parts.
    package init(module: SchemaModuleID, column: String, defect: RowDefect) {
        self.module = module
        self.column = column
        self.defect = defect
    }
}

/// Why one stored value could not be decoded.
package enum RowDefect: Sendable, Hashable {
    /// The column holds a storage class the decoder does not accept.
    case unexpectedStorage(found: StoredValueKind)
    /// A persisted enum code this build does not know (never read as a default, DC 2.2).
    case unknownCode(Int64)
    /// A value outside the range its type allows (a negative counter, a wrong-length ID).
    case outOfRange
    /// A sealed blob failed AES-GCM authentication: wrong key, wrong row or damaged bytes (DC 2.3).
    case sealedAuthenticationFailed
    /// A sealed blob is too short or carries an unknown codec version.
    case sealedFormat
    /// Stored JSON did not decode.
    case undecodableJSON
    /// The query returned fewer columns than the decoder reads.
    case missingColumn
}

/// The storage class found in a column, named without its payload.
package enum StoredValueKind: Sendable, Hashable {
    /// `INTEGER`.
    case integer
    /// `REAL`.
    case real
    /// `TEXT`.
    case text
    /// `BLOB`.
    case blob
    /// `NULL`.
    case null
}

/// The constraint a failing statement violated (`StoreFailure.constraint`).
package struct ConstraintName: Sendable, Hashable {
    /// The kind of constraint.
    package let kind: ConstraintKind
    /// SQLite's description of it (for example `UNIQUE constraint failed: command.command_id`), or Fabric's
    /// own for invariants checked in Swift.
    package let detail: String

    /// A constraint name from its parts.
    package init(kind: ConstraintKind, detail: String) {
        self.kind = kind
        self.detail = detail
    }
}

/// The kinds of constraint a store reports.
package enum ConstraintKind: Sendable, Hashable {
    /// `UNIQUE` or `PRIMARY KEY`.
    case unique
    /// `NOT NULL`.
    case notNull
    /// `CHECK`.
    case check
    /// `FOREIGN KEY` (no Fabric table declares one, DC 2.1).
    case foreignKey
    /// A `STRICT` column type mismatch.
    case datatype
    /// Another SQLite constraint, by extended code.
    case other(extendedCode: Int32)
    /// An invariant FabricStore checks in Swift (for example a lease used with another store).
    case storeInvariant
}

/// The stable name of a projection, used in logs, audits and `StoreFailure` (backbone 2.3).
package struct ProjectionName: Sendable, Hashable, CustomStringConvertible {
    /// The name, such as `RoomSummary`.
    package let rawValue: String

    /// A projection name.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The search index projection, which FTS5 corruption degrades (DC 2.3, D15).
    package static let searchIndex = ProjectionName("SearchIndex")

    /// The name itself; projection names are Fabric constants and log `.public`.
    package var description: String { rawValue }
}
