package import FabricCore
package import FabricPresentation
package import FabricProtocol
package import FabricRichText
package import Foundation

/// What the user is completing at the caret (ES 1.8.6 rule 4): `@` members, `#` rooms, `:` emoji and image packs,
/// `/` commands (only at the start of the message).
nonisolated package struct AutocompleteQuery: Sendable, Equatable {
    /// What kind of thing is being completed.
    package let kind: AutocompleteKind
    /// The text typed after the trigger.
    package let text: String
    /// The UTF-16 range of the trigger and the typed text in the composer, which an accepted suggestion replaces.
    package let range: NSRange

    /// A query from its parts.
    package init(kind: AutocompleteKind, text: String, range: NSRange) {
        self.kind = kind
        self.text = text
        self.range = range
    }
}

/// The kinds of completion.
nonisolated package enum AutocompleteKind: Sendable, Equatable {
    /// `@`: a member of the room.
    case member
    /// `#`: a room.
    case room
    /// `:`: an emoji or a custom emoji of an image pack (at least two characters typed).
    case emoji
    /// `/` at the start of the message: a slash command.
    case command
}

/// Finding the query at the caret.
///
/// The trigger is the nearest `@`, `#`, `:` or `/` before the caret, at the start of the line or after whitespace,
/// with no whitespace between it and the caret; at most 255 UTF-16 units are examined for a Matrix ID, or 64 for other triggers, so a keystroke costs a bounded amount
/// of work whatever the text's length (PERF-04).
nonisolated package enum AutocompleteTrigger {
    /// How far back from the caret a trigger is looked for.
    package static let lookBehind = 64
    /// Matrix identifiers can use the full 255-unit completion window.
    static let memberLookBehind = 255

    /// The query of a line whose text up to the caret is `line`, starting at `lineStart` in the composer; `position`
    /// says whether the line starts the message, where alone `/` starts a command.
    package static func query(inLine line: String, lineStart: Int, position: MessageLinePosition) -> AutocompleteQuery? {
        let units = Array(line.utf16)
        let floor = max(0, units.count - memberLookBehind)
        var index = units.count - 1
        while index >= floor {
            let unit = units[index]
            if isSpace(unit) {
                return nil
            }
            if let kind = kind(of: unit), index == 0 || isSpace(units[index - 1]), kind == .member || units.count - index <= lookBehind {
                let typed = String(decoding: units[(index + 1)...], as: UTF16.self)
                switch kind {
                case .command where !(position == .first && index == 0): return nil
                case .emoji where typed.utf16.count < 2: return nil
                case .member, .room, .emoji, .command:
                    return AutocompleteQuery(kind: kind, text: typed, range: NSRange(location: lineStart + index, length: units.count - index))
                }
            }
            index -= 1
        }
        return nil
    }

    /// The kind a trigger unit starts.
    private static func kind(of unit: UInt16) -> AutocompleteKind? {
        switch unit {
        case UInt16(UInt8(ascii: "@")): .member
        case UInt16(UInt8(ascii: "#")): .room
        case UInt16(UInt8(ascii: ":")): .emoji
        case UInt16(UInt8(ascii: "/")): .command
        default: nil
        }
    }

    /// Whether a unit is whitespace.
    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0xA0 || unit == 0x2028 || unit == 0x2029
    }
}

/// Where a line sits in the message, which decides whether a `/` at its start begins a slash command (ES 1.8.6
/// rule 10: commands are recognised only at the message start).
nonisolated package enum MessageLinePosition: Sendable, Equatable {
    /// The message's first line, whose start is the message start.
    case first
    /// Any later line.
    case later
}

/// One suggestion.
nonisolated package struct AutocompleteSuggestion: Sendable, Equatable {
    /// What the popup shows: the name, `:name:` or command.
    package let title: String
    /// What accepting it inserts.
    package let insertion: AutocompleteInsertion
    /// The 24 pt picture before the title (C58): the emoji, the person's or the room's avatar, or none.
    package let leading: SuggestionLeading
    /// The grey words after the title (a person's user ID, a room's address), or nil.
    package let detail: String?
    /// The label of the section the suggestion is listed under (a command's kind, C-424), or nil for an unsectioned list.
    package let section: String?
    /// A person's presence, drawn after their name as Slack's list draws it; nil draws none.
    package let presence: PresenceMark?

    /// A suggestion from its parts.
    package init(
        title: String, insertion: AutocompleteInsertion, leading: SuggestionLeading = .none, detail: String? = nil, section: String? = nil,
        presence: PresenceMark? = nil
    ) {
        self.title = title
        self.insertion = insertion
        self.leading = leading
        self.detail = detail
        self.section = section
        self.presence = presence
    }
}

/// The picture a suggestion row shows before its title, 24 pt (C58, Slack's `message-actions/060`, `composer/005`).
nonisolated package enum SuggestionLeading: Sendable, Equatable {
    /// The app's own icon, before a slash command, where Slack shows the command's app.
    case app
    /// No picture: the title starts at the row's inset.
    case none
    /// An emoji, drawn as text.
    case emoji(String)
    /// A person's avatar: Slack's default avatar coloured by their user ID (C28).
    case person(userID: String)
    /// A room's avatar: its monogram coloured by its room ID (C28).
    case room(roomID: String, name: String?)
    /// A custom emoji's image from an image pack, fitted into the picture.
    case packImage(MxcUri)
    /// A room's # or lock, as the sidebar draws it.
    case roomAccess(RoomAccessGlyph)
    /// Slack's megaphone, for `@room`.
    case megaphone
}

/// What an accepted suggestion inserts in place of the query.
nonisolated package enum AutocompleteInsertion: Sendable, Equatable {
    /// A pill for a member, room or `@room`, with its display text.
    case pill(MentionTarget, displayText: String)
    /// Plain text (an emoji, a command name).
    case text(String)
    /// A custom emoji: the pack image as an emote attachment (DESIGN.md C57, C58).
    case emote(ImagePackImage)
}

/// Where suggestions come from: DC's member name index for `@`, the room list for `#`, the generated emoji table and
/// image packs for `:`, the command list for `/`, wired by the composition root.
///
/// It runs off the main actor, returns at most `limit` results, and should stop early when its task is cancelled:
/// the next keystroke cancels it (PERF-04).
nonisolated package protocol AutocompleteSource: Sendable {
    /// The suggestions for `query`, computed on the concurrent executor.
    @concurrent func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion]
    /// The rooms that typed `#name`s name exactly, by name, linked as choosing each from the `#` list links it.
    @concurrent func typedRooms(named names: Set<String>) async -> [String: MentionTarget]
}

extension AutocompleteSource {
    /// A source without rooms links none.
    @concurrent package func typedRooms(named names: Set<String>) async -> [String: MentionTarget] { [:] }
}

/// A room can offer its members immediately and then append additional people found through the account directory.
nonisolated package protocol MemberDirectorySuggestions: AutocompleteSource {
    /// Additional matches for the same text, excluding people already offered by the room.
    @concurrent func directorySuggestions(for text: String, after local: [AutocompleteSuggestion], limit: Int) async -> [AutocompleteSuggestion]
}
