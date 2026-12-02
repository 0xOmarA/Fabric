internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricSearch
internal import FabricStrings

/// A query as a person reads it. The ranges retain the selected room IDs when the surrounding words are edited, even
/// when multiple rooms have the same name. Editing a clause itself gives that clause back to the parser.
@MainActor
struct SearchConversationQuery {
    /// One displayed clause and the exact text it replaces.
    struct Replacement {
        /// The clause in the field.
        let range: NSRange
        /// The clause in the executable query.
        let original: String
    }

    /// The query handed to the engine.
    let raw: String
    /// The text in the editor.
    let shown: String
    /// The slot of each icon in the displayed query, with the sidebar's conversation.
    let badges: [SearchConversationBadge]
    /// The clauses whose meaning was projected for display.
    private let replacements: [Replacement]

    /// Projects the conversation clauses without changing the words or the stored query.
    init(_ raw: String, conversation: (String) -> SearchConversation?, inlineIcons: Bool = false) {
        self.raw = raw
        let output = NSMutableString(string: raw)
        var shift = 0
        var replacements: [Replacement] = []
        var badges: [SearchConversationBadge] = []
        for clause in SearchFilterText(raw).clauses {
            guard case .filter(.in, let value) = clause.kind else {
                continue
            }
            let found = conversation(value)
            guard found != nil || value.hasPrefix("!") else {
                continue
            }
            let name = found.map { SearchWords.conversationName($0) } ?? L10n.searchUnnamedConversation()
            let badge = inlineIcons ? found.flatMap { SearchConversationBadge.isDrawn($0.mark) ? $0 : nil } : nil
            let glyph = badge != nil ? "\u{2003}" : ""
            let prefix = clause.excluded ? "-in:" : "in:"
            let shown = prefix + (name.contains(where: \.isWhitespace) || !glyph.isEmpty ? "\"\(glyph)\(name)\"" : name)
            var range = NSRange(clause.range, in: raw)
            range.location += shift
            if let badge {
                badges.append(SearchConversationBadge(index: range.location + (prefix as NSString).length + 1, conversation: badge))
            }
            output.replaceCharacters(in: range, with: shown)
            let length = (shown as NSString).length
            shift += length - range.length
            replacements.append(Replacement(range: NSRange(location: range.location, length: length), original: String(raw[clause.range])))
        }
        shown = output as String
        self.replacements = replacements
        self.badges = badges
    }

    /// Converts an edited display back to its query and maps the editor's caret into that query.
    func edited(_ text: String, caret: Int) -> (text: String, caret: Int) {
        let before = Array(shown.utf16)
        let after = Array(text.utf16)
        let prefix = zip(before, after).prefix { $0 == $1 }.count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let delta = after.count - before.count
        let query = NSMutableString(string: text)
        var position = caret
        for replacement in replacements.reversed() {
            var range = replacement.range
            if range.location >= before.count - suffix {
                range.location += delta
            } else if NSMaxRange(range) > prefix {
                continue
            }
            let originalLength = (replacement.original as NSString).length
            if caret >= NSMaxRange(range) {
                position += originalLength - range.length
            } else if caret > range.location {
                position -= caret - range.location - originalLength
            }
            query.replaceCharacters(in: range, with: replacement.original)
        }
        return (query as String, position)
    }

    /// Places a caret from the query into the corresponding displayed clause or the surrounding text.
    func shownCaret(_ caret: Int) -> Int {
        var offset = 0
        for replacement in replacements {
            let start = replacement.range.location - offset
            let length = (replacement.original as NSString).length
            if caret <= start {
                break
            }
            if caret < start + length {
                return NSMaxRange(replacement.range)
            }
            offset += replacement.range.length - length
        }
        return caret + offset
    }
}

/// The lock or person shown beside a selected conversation's name.
@MainActor
struct SearchConversationBadge {
    /// The placeholder character in the displayed query.
    let index: Int
    /// The room's sidebar identity.
    let conversation: SearchConversation

    /// The local member photo that this slot can show.
    var photo: MxcUri? {
        switch conversation.mark {
        case .person, .group: conversation.photo
        default: nil
        }
    }

    /// Public rooms already have the sidebar's number in their displayed names.
    static func isDrawn(_ mark: SearchRoomMark) -> Bool {
        switch mark {
        case .privateRoom, .person, .group, .personNotKnown: true
        default: false
        }
    }

    /// The same lock symbol and person picture or fallback the window uses elsewhere.
    func image(font: NSFont, ink: NSColor, photo: CGImage?) -> NSImage? {
        let side = font.pointSize * 0.85
        switch conversation.mark {
        case .privateRoom:
            return FabricSymbol.image(SymbolUse(.person2, side), hierarchicalColour: ink)
        case .person(let user), .group(let user):
            return (photo.map(AvatarContent.photo) ?? .defaultAvatar(userID: user)).image(side: side)
        case .personNotKnown:
            return AvatarContent.personNotKnown.image(side: side)
        default:
            return nil
        }
    }

    /// Adds the icon to a label without letting an attachment stand in for its spoken text.
    func attach(to label: NSMutableAttributedString, at offset: Int, font: NSFont, photo: CGImage?) {
        let at = offset + index
        guard at < label.length, let icon = image(font: font, ink: FabricColor.color(.bodyText), photo: photo)
        else {
            return
        }
        let attachment = NSTextAttachment()
        attachment.image = icon
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - icon.size.height) / 2, width: icon.size.width + 3, height: icon.size.height)
        label.replaceCharacters(in: NSRange(location: at, length: 1), with: NSAttributedString(attachment: attachment))
    }
}

/// The current query badges' photos, shared by the title and In chip when they display the same conversation.
@MainActor
final class SearchConversationBadgePhotos {
    /// The requested size for both search surfaces.
    private static let pixels = 32
    /// Subscriptions tied to the account that resolved the current query.
    private var people: TimelinePeoplePhotos?
    /// Refreshes the pictures in place when a decode finishes.
    var changed: () -> Void = {}

    /// Requests exactly the photos the current projection displays.
    func follow(_ badges: [SearchConversationBadge], from source: (any RoomAvatarImages)?) {
        let wanted = Set(badges.compactMap(\.photo).map { PersonPhoto(uri: $0, pixels: Self.pixels) })
        guard let source, !wanted.isEmpty else {
            clear()
            return
        }
        if people?.source !== source {
            clear()
            let next = TimelinePeoplePhotos(source: source)
            next.onPhoto = { [weak self] _ in self?.changed() }
            people = next
        }
        people?.want(wanted)
    }

    /// The decoded photo for a slot in the current projection.
    func image(for uri: MxcUri?) -> CGImage? {
        uri.flatMap { people?.images[PersonPhoto(uri: $0, pixels: Self.pixels)] }
    }

    /// Releases the previous query's photos.
    func clear() {
        people?.releaseAll()
        people = nil
    }

    /// A discarded search surface gives back any interests it still holds.
    isolated deinit {
        clear()
    }
}
