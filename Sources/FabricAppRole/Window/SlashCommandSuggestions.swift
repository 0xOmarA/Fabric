package import FabricUI

/// The composer's suggestions for `/` (ES 1.8.6): the slash commands the composer understands, matched by prefix in
/// list order. `@` members, `#` rooms and `:` emoji have no source in this build (DC has no member-name index and the
/// emoji table is not generated yet), so those queries get no suggestions rather than invented ones.
///
/// ```swift
/// let composer = ComposerController(configuration: ComposerConfiguration(..., suggestions: SlashCommandSuggestions(), time: time, presentation: .onScreen))
/// ```
nonisolated package struct SlashCommandSuggestions: AutocompleteSource {
    /// The commands `ComposerIntent` reads, in the order they are offered.
    package static let commands = ["me", "shrug", "plain", "spoiler", "myroomnick", "topic", "invite", "join", "leave", "ban", "unban", "kick"]

    /// The source.
    package init() {}

    /// The commands starting with the typed text, at most `limit`.
    @concurrent package func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        guard case .command = query.kind else {
            return []
        }
        let typed = query.text.lowercased()
        return Self.commands.filter { $0.hasPrefix(typed) }.prefix(limit).map { AutocompleteSuggestion(title: "/" + $0, insertion: .text("/" + $0 + " ")) }
    }
}
