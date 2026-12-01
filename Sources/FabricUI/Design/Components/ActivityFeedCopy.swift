package import AppKit
package import FabricCore
package import FabricNotify
internal import FabricStrings

/// Translates typed and account-scoped Activity content into the row's display text and reason icon.
package enum ActivityFeedCopy {
    /// A private profile or view title, revealed for display in the corresponding account window.
    package static func title(_ name: UserText) -> String { name.revealForDisplay() }

    /// The safe current message snapshot. Undecrypted and unavailable messages have no snippet.
    package static func snippet(_ preview: FabricNotify.MessagePreview) -> String {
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

    /// Uses the same reason order as the row's spoken context. Mixed notifications keep one glyph.
    @MainActor
    package static func glyph(_ reasons: ActivityReasons, label: String) -> NSImage? {
        let symbol: SymbolName
        if reasons.contains(.invitation) { symbol = .personBadgePlus }
        else if !reasons.intersection(.mentions).isEmpty { symbol = .atCircle }
        else if reasons.contains(.thread) { symbol = .textBubble }
        else if reasons.contains(.direct) { return SlackGlyph.directMessages.image(label: label) }
        else if reasons.contains(.reaction) { symbol = .heart }
        else { symbol = .number }
        return FabricSymbol.image(SymbolUse(symbol, 14))
    }
}
