/// The kinds of Fabric database file, each with its fixed durability, corruption policy and schema rule
/// (backbone 2.4, 3.1, 3.8).
///
/// Durability and the corruption policy are properties of the file, chosen when it is opened and never
/// changed: neither pragma can be raised for a transaction already in progress (backbone F4), so a
/// per-transaction choice cannot work.
package enum StoreFileKind: Sendable, Hashable, CaseIterable {
    /// `accounts/<key>/store.sqlite`: the fenced account store.
    case accountStore
    /// `accounts/<key>/inbox.sqlite`: the multi-writer command inbox.
    case inbox
    /// `registry.sqlite`: the account registry and logout journal.
    case registry
    /// `agent.sqlite`: the agent's status rows.
    case agentStatus
    /// `ui.sqlite`: the app's UI state.
    case uiState

    /// How the file's commits survive failures (backbone 2.4 table).
    package var durability: StoreDurability {
        switch self {
        case .accountStore, .inbox, .registry: .powerSafe
        case .agentStatus, .uiState: .crashSafe
        }
    }

    /// What happens when the file is found corrupt (backbone 2.4 table).
    package var corruptionPolicy: CorruptionPolicy {
        switch self {
        case .accountStore, .inbox, .registry: .salvageReadOnly
        case .agentStatus, .uiState: .recreate
        }
    }

    /// How the file's schema may evolve between builds (backbone 3.8).
    package var evolution: SchemaEvolution {
        switch self {
        case .accountStore: .ownerMigrated
        case .inbox, .registry, .agentStatus, .uiState: .additive
        }
    }

    /// Who makes the folder that holds the file (backbone 3.1).
    package var folder: StoreFolder {
        switch self {
        case .accountStore, .inbox: .accountDirectory
        case .registry, .agentStatus, .uiState: .createdOnOpen
        }
    }
}

/// How a database's commits survive failures (backbone 2.4; fixed per `StoreFileKind`).
package enum StoreDurability: Sendable, Equatable {
    /// WAL, `synchronous=FULL`, `fullfsync=1`, `checkpoint_fullfsync=1`: a commit survives power loss.
    case powerSafe
    /// WAL, `synchronous=NORMAL`, `fullfsync=0`, `checkpoint_fullfsync=1`: a commit survives a process
    /// crash or kill; the last commits may be lost on power loss, never corrupted, because every
    /// checkpoint flushes the database pages with `F_FULLFSYNC` before the WAL can restart (F3).
    case crashSafe
}

/// What happens when a database file is found corrupt (backbone 2.4, 5.2; fixed per `StoreFileKind`).
package enum CorruptionPolicy: Sendable, Equatable {
    /// User data, crypto state or commands: read-only salvage, never replaced (5.2, 5.4).
    case salvageReadOnly
    /// Bookkeeping or UI state that holds no crypto state and that its owner can rebuild from the account
    /// store and the OS: the damaged file is renamed aside (`<name>.corrupt-<n>`, kept, never deleted
    /// automatically) and a new empty file is created, then the owning subsystem's recovery runs (PN, ES).
    case recreate
}

/// How a file's schema may differ between the builds that open it (backbone 3.8).
package enum SchemaEvolution: Sendable, Equatable {
    /// Fenced: only the owner migrates, and a module newer than the build makes the file read-only for it.
    case ownerMigrated
    /// Not fenced: newer builds only add, so an older build keeps reading and writing unless a module's
    /// `min_reader_build` or `min_writer_build` excludes it.
    case additive
}

/// Who makes the folder that holds a database file (backbone 3.1; fixed per `StoreFileKind`).
package enum StoreFolder: Sendable, Equatable {
    /// `accounts/<AccountKey>/`: only the store's creation makes it (`AccountStoreFile`), and the logout journal's
    /// wipe moves it to its tombstone (EI 1.11). Opening a file in it never creates it, so a process that opens the
    /// file after the wipe cannot bring the account directory back.
    case accountDirectory
    /// A folder outside the account directories (the data root): opening the file creates it when it is missing.
    case createdOnOpen
}
