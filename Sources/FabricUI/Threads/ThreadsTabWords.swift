internal import FabricCore
package import FabricPresentation
internal import FabricStrings
package import Foundation

/// The words of a Threads tab card's head (DESIGN.md C54, Slack's Threads view): who took part in the thread, as
/// Slack says them under the conversation's name ("Greg Taylor and you", `threads/028`; "derek, Mary Clare, and 11
/// others", `threads/032`). The names are the members' names in the room, read with the card.
///
/// ```swift
/// let line = ThreadsTabWords.people(card.people, withYou: card.withYou, locale: locale)
/// ```
nonisolated package enum ThreadsTabWords {
    /// A card's people: their names (the user ID while a member has none), "you" last when the account took part, and
    /// past three, the first two names and how many more ("Ava Chen, Ben Ortiz, and 4 others"); "Just you" when the
    /// account took part alone, as Slack's Threads view says it.
    package static func people(_ people: [ThreadReplier], withYou: Bool, locale: Locale) -> String {
        let names = people.map { $0.name?.revealForDisplay() ?? $0.user.rawValue }
        if names.isEmpty, withYou {
            return L10n.threadsTabPeopleJustYou()
        }
        let total = names.count + (withYou ? 1 : 0)
        let shown: [String] =
            if total > 3 {
                Array(names.prefix(2)) + [L10n.threadsTabPeopleOthers(count: total - min(names.count, 2))]
            } else {
                names + (withYou ? [L10n.threadsTabPeopleYou()] : [])
            }
        return shown.formatted(.list(type: .and).locale(locale))
    }
}
