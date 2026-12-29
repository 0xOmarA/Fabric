package import AppKit
package import FabricComponents
package import FabricCore
package import FabricNotify
internal import FabricPresentation
internal import FabricStrings

/// Translates typed and account-scoped Activity content into the row's display text and reason icon.
nonisolated package enum ActivityFeedCopy {
    /// A private profile or view title, revealed for display in the corresponding account window.
    package static func title(_ name: UserText) -> String { name.revealForDisplay() }

    /// A message shows a short status when its body is unavailable. Reactions keep their own description.
    package static func snippet(_ preview: ActivityPreview) -> String {
        let text = snippet(preview.message)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, preview.reaction == nil, case .message = preview.target {
            return L10n.activityInboxPreviewUnavailable()
        }
        return text
    }

    /// The readable content of the message, without the status shown in the row.
    private static func snippet(_ preview: FabricNotify.MessagePreview) -> String {
        switch preview {
        case .text(let phrase), .emote(let phrase), .poll(let phrase): title(phrase)
        case .file(let name): title(name.name)
        case .media(let kind):
            switch kind {
            case .image: L10n.activityInboxImage()
            case .video: L10n.activityInboxVideo()
            case .audio: L10n.activityInboxAudio()
            case .sticker: L10n.activityInboxSticker()
            case .location: L10n.activityInboxLocation()
            }
        case .hidden: ""
        }
    }

    /// `pills` of the message's `body` where `text` shows it, whole or inside a reaction's line; none when it does not.
    package static func pills(_ pills: [ActivityPreviewPill], of body: String, in text: String) -> [ActivityFeedPill] {
        let shown = (text as NSString).range(of: body, options: .backwards)
        guard !body.isEmpty, shown.location != NSNotFound else { return [] }
        return pills.enumerated().map { index, pill in
            ActivityFeedPill(
                range: NSRange(location: shown.location + pill.range.lowerBound, length: pill.range.count),
                isOwnMention: pill.isOwnMention, linkIndex: index)
        }
    }

    /// Matches complete input terms against visible room, sender and preview text within the account's local reader.
    package static func search(_ input: String, locale: Locale) -> ActivitySearchPredicate? {
        let terms = input.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return nil }
        return { preview in
            let room = RoomListText.title(RoomTitle(preview.roomLabel, locale: locale), locale: locale)
            let sender: String
            switch preview.actorLabel {
            case .name(let name): sender = title(name)
            case .userId(let user): sender = user.rawValue
            case nil: sender = ""
            }
            let reaction = preview.reaction.flatMap(EmojiNames.shortName(of:)) ?? ""
            let text = [room, sender, preview.actor?.rawValue ?? "", snippet(preview.message), preview.threadSubject.map(title) ?? "",
                        preview.reaction ?? "", reaction].joined(separator: " ")
            return terms.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil }
        }
    }

    /// Uses the same reason order as the row's spoken context. Mixed notifications keep one glyph.
    @MainActor
    package static func glyph(_ reasons: ActivityReasons, label: String) -> NSImage? {
        let symbol: SymbolName
        if reasons.contains(.invitation) { symbol = .personBadgePlus }
        else if !reasons.intersection(.mentions).isEmpty { symbol = .atCircle }
        else if reasons.contains(.thread) { symbol = .textBubble }
        else if reasons.contains(.direct) { return SlackGlyph.directMessages.image(label: label) }
        else if reasons.contains(.reaction) { return ActivityFilterLook.Glyph.reaction.image }
        else if reasons.contains(.reminder) { return ActivityFilterLook.Glyph.reminder.image }
        else if reasons.contains(.app) { return ActivityFilterLook.Glyph.apps.image }
        else { symbol = .number }
        return FabricSymbol.image(SymbolUse(symbol, 14))
    }
}
