internal import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricSync
package import Foundation

/// The words that say who reacted with a reaction (DESIGN.md C49, Slack's who-reacted tooltip): "Ava Chen and Ben Ortiz
/// reacted with Party Popper"; "You" first when the account reacted; three names at most, then "and 4 others". The pill's
/// tooltip says the sentence with the reaction's `:name:`, the message's VoiceOver label with its spoken name. The names
/// are the ones the timeline shows for those people in the room; only a row read without its reactors falls back to how
/// many reacted.
nonisolated package enum ReactionWords {
    /// The sentence for `reaction`, its names joined as `locale` joins a list, the reaction called `name` when given.
    package static func whoReacted(_ reaction: ReactionItem, locale: Locale, name given: String? = nil) -> String {
        let name = given ?? EmojiNames.reaction(reaction.key)
        guard let names = names(of: reaction) else {
            if reaction.own != .none, reaction.count <= 1 {
                return L10n.actionsReactedWith(names: L10n.actionsReactorYou(), reaction: name)
            }
            return L10n.actionsPeopleReactedWith(count: Int(clamping: reaction.count), reaction: name)
        }
        return L10n.actionsReactedWith(names: names.formatted(.list(type: .and).locale(locale)), reaction: name)
    }

    /// The names `whoReacted` starts with, as it joins them ("You", "Ava Chen and 2 others"), which the hover card sets
    /// apart from the rest of the sentence; nil where the sentence names nobody ("3 people reacted with …").
    package static func namesPart(of reaction: ReactionItem, locale: Locale) -> String? {
        guard let names = names(of: reaction) else {
            return reaction.own != .none && reaction.count <= 1 ? L10n.actionsReactorYou() : nil
        }
        return names.formatted(.list(type: .and).locale(locale))
    }

    /// The names a sentence lists: "You" when the account reacted, then the other reactors the row read, three names in
    /// all at most, then how many more reacted; nil when the row did not read its reactors or read none of a count
    /// that has some.
    static func names(of reaction: ReactionItem) -> [String]? {
        guard case .named(let reactors) = reaction.reactors else {
            return nil
        }
        let own = reaction.own != .none
        var names = own ? [L10n.actionsReactorYou()] : []
        let others = reactors.prefix(ReactorNames.shownLimit - names.count)
        names += others.map { SenderText.text(of: $0).revealForDisplay() }
        let more = reaction.count - (own ? 1 : 0) - Int64(others.count)
        guard !names.isEmpty else {
            return nil
        }
        if more > 0 {
            names.append(L10n.actionsReactorOthers(count: Int(clamping: more)))
        }
        return names
    }
}
