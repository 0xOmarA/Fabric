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

    /// The commands starting with the typed text, at most `limit`, each with what it takes on its first line and what it
    /// does on its second, as Slack's command menu lists them, with no headings.
    @concurrent package func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        guard case .command = query.kind else {
            return []
        }
        let typed = query.text.lowercased()
        return Self.commands.filter { $0.hasPrefix(typed) }.prefix(limit).map { command in
            let usage = (["/" + command] + [AppCopy.slashCommandArguments[command]].compactMap(\.self)).joined(separator: " ")
            return AutocompleteSuggestion(
                title: usage, insertion: .text("/" + command + " "), leading: .app, detail: AppCopy.slashCommandDescriptions[command])
        }
    }
}
