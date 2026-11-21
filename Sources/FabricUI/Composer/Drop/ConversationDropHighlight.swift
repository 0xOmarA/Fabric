package import AppKit
package import FabricComponents
internal import FabricAccount
internal import FabricCore
internal import FabricStrings

/// Slack's drop highlight over a conversation card while files are dragged over it: the card dims under `modalScrim`, a
/// 2 pt dashed edge 8 pt inside the card (radius 12) marks the target, in `accent` where the drop is taken and in
/// `metaText` where it is refused, and a Liquid Glass card in the middle says where the files go ("Upload to
/// #design-review", "Files are added to your message, ready to send.") or why they can't go there. It never takes a
/// click: the drag passes through it to the card under it.
///
/// ```swift
/// highlight.show(.accepts(title: "Upload to #design-review"))
/// ```
package final class ConversationDropHighlight: ConversationDropSurface {
    /// What the highlight says.
    package enum Content: Equatable {
        /// The files become chips; the title names the conversation.
        case accepts(title: String)
        /// The drop is refused, with this title and explanation.
        case refused(title: String, detail: String)

        /// The highlight for `acceptance` over the conversation `subject`; `nil` where nothing is shown.
        init?(_ acceptance: ComposerDropAcceptance, subject: ComposerSubject) {
            switch acceptance {
            case .attaches:
                self = .accepts(title: Self.title(of: subject))
            case .refused(.cannotSend):
                self = .refused(title: L10n.composerDropRefusedTitle(), detail: L10n.composerDropRefusedDetail())
            case .refused(.needsFullAccount):
                self = .refused(title: L10n.composerDropRefusedTitle(), detail: GuestCopy.needsFullAccount(.sendAttachment))
            case .unavailable:
                return nil
            }
        }

        /// "Upload to #design-review" for a room anyone can join, "Upload to Ava Chen" otherwise.
        static func title(of subject: ComposerSubject) -> String {
            guard !subject.name.isEmpty else {
                return L10n.composerDropTitleUnnamed()
            }
            let name = subject.glyph == .number ? "#" + subject.name : subject.name
            return L10n.composerDropTitle(name: UserText(name))
        }

        /// The first line.
        package var title: String {
            switch self {
            case .accepts(let title), .refused(let title, _): title
            }
        }

        /// The second line.
        package var detail: String {
            switch self {
            case .accepts: L10n.composerDropDetail()
            case .refused(_, let detail): detail
            }
        }

        /// Whether the drop is taken.
        var accepts: Bool {
            if case .accepts = self { true } else { false }
        }
    }

    /// What the highlight shows.
    package private(set) var content = Content.accepts(title: "")
    /// Resolves the composer and account roles for the kit's drag feedback.
    package init(frame: NSRect = .zero) {
        super.init(
            frame: frame, titleFont: FabricFont.font(size: Self.titleSize, weight: .bold, design: .standard),
            detailFont: FabricFont.font(size: Self.detailSize, weight: .regular, design: .standard),
            titleInk: FabricColor.color(.glassLabel), detailInk: FabricColor.color(.glassSecondary),
            scrim: FabricColor.color(.modalScrim), accepted: FabricColor.color(.accent), refused: FabricColor.color(.metaText))
    }

    /// The highlight is installed in code.
    package required init?(coder: NSCoder) { nil }

    /// Presents the localized accept or refusal content without altering the host's drop policy.
    package func show(_ content: Content) {
        guard content != self.content || titleField.stringValue.isEmpty else { return }
        self.content = content
        show(
            title: content.title, detail: content.detail, accepts: content.accepts,
            symbol: FabricSymbol.image(SymbolUse(content.accepts ? .docOnDoc : .nosign, Self.glyphSize)))
    }
}
