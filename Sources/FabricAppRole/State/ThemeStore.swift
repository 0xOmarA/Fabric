package import FabricStore

/// The themes the person brought in and the one chosen, in `ui.sqlite` (DESIGN.md 2.7.6), off the main actor.
///
/// ```swift
/// let store = ThemeStore(database: state.database)
/// let id = try await store.add(file: theme.json())
/// try await store.choose(id)
/// ```
package actor ThemeStore {
    /// The open `ui.sqlite`.
    private let database: SharedDatabase

    /// A store over the open file.
    package init(database: SharedDatabase) {
        self.database = database
    }

    /// The themes and the choice, read together.
    package func contents() async throws(StoreFailure) -> StoredThemes {
        try await database.read { txn throws(StoreFailure) in
            let themes = try txn.query(ThemeListQuery.all, NoBindings()).map { StoredTheme(id: $0.id, file: $0.file) }
            let chosen = try txn.query(ThemeNumberQuery.chosen, NoBindings()).first?.value
            return StoredThemes(themes: themes, chosen: themes.contains { $0.id == chosen } ? chosen : nil)
        }
    }

    /// Keeps `file` as a new theme and can select it in the same transaction.
    package func add(file: String, choosing: Bool = false) async throws(StoreFailure) -> Int64 {
        try await database.write { txn throws(StoreFailure) in
            let id = try txn.query(ThemeNumberQuery.nextID, NoBindings()).first?.value ?? 1
            try txn.execute(ThemeStatement.add, .theme(id: id, file: file))
            if choosing {
                try txn.execute(ThemeStatement.choose, .id(id))
            }
            return id
        }
    }

    /// Removes the theme `id`; when it was chosen, the window goes back to Aubergine.
    package func remove(_ id: Int64) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(ThemeStatement.forgetChoice, .id(id))
            try txn.execute(ThemeStatement.remove, .id(id))
        }
    }

    /// Chooses the theme `id`, or Aubergine for nil.
    package func choose(_ id: Int64?) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            if let id {
                try txn.execute(ThemeStatement.choose, .id(id))
            } else {
                try txn.execute(ThemeStatement.chooseBuiltIn, .none)
            }
        }
    }
}

/// The stored themes and the one chosen.
nonisolated package struct StoredThemes: Sendable, Equatable {
    /// The themes, in the order they were brought in.
    package let themes: [StoredTheme]
    /// The chosen theme's id, or nil for Aubergine (also when the choice names no stored theme).
    package let chosen: Int64?

    /// No theme brought in, Aubergine chosen.
    package static let none = StoredThemes(themes: [], chosen: nil)

    /// Stored themes and a choice.
    package init(themes: [StoredTheme], chosen: Int64?) {
        self.themes = themes
        self.chosen = chosen
    }
}

/// One stored theme: its id and its file.
nonisolated package struct StoredTheme: Sendable, Equatable {
    /// The id.
    package let id: Int64
    /// The file, as Fabric writes it.
    package let file: String

    /// A stored theme of its parts.
    package init(id: Int64, file: String) {
        self.id = id
        self.file = file
    }
}
