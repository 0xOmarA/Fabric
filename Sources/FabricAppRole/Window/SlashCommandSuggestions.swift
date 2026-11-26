package import FabricUI

/// The composer's suggestions for `/` (ES 1.8.6): the slash commands the composer understands, matched by prefix in
/// list order. Every other kind gets none here: `ComposerSuggestions` answers `@` and `#` from the store and `:` from the
/// emoji table.
///
/// ```swift
/// let composer = ComposerController(configuration: ComposerConfiguration(..., suggestions: SlashCommandSuggestions(), time: time, presentation: .onScreen))
/// ```
nonisolated package struct SlashCommandSuggestions: AutocompleteSource {
    /// The commands `ComposerIntent` reads, in the order they are offered.
    package static let commands = ["me", "shrug", "plain", "spoiler", "myroomnick", "topic", "invite", "join", "leave", "ban", "unban", "kick"]

    /// The source.
    package init() {}

    /// The commands starting with the typed text, at most `limit`, each with what it takes and does, under the label
    /// of its kind (C-424).
    @concurrent package func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        guard case .command = query.kind else {
            return []
        }
        let typed = query.text.lowercased()
        return Self.commands.filter { $0.hasPrefix(typed) }.prefix(limit).map {
            AutocompleteSuggestion(
                title: "/" + $0, insertion: .text("/" + $0 + " "), detail: AppCopy.slashCommandDetails[$0], section: AppCopy.slashCommandSections[$0])
        }
    }
}
