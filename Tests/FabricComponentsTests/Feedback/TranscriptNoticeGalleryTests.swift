import AppKit
import FabricComponents
import Testing

/// The transcript's word and link geometry under all four appearance settings.
@MainActor
struct TranscriptNoticeGalleryTests {
    /// Passive and actionable alternatives seen in the transcript.
    enum Case: CaseIterable, Sendable {
        /// Waiting for a device's message key.
        case waiting
        /// A decryption failure with its explanation link.
        case unable
        /// A constrained message replacement that gives up space to its reveal link.
        case reveal
        /// The history action fits next to the last words.
        case restore
        /// The history action needs a separate line.
        case importKeys

        /// The wording as resolved by the transcript.
        var text: String {
            switch self {
            case .waiting: "Waiting for this message…"
            case .unable: "Unable to decrypt"
            case .reveal: "Sent from a device its owner hasn't verified"
            case .restore: "Your backup may have the keys."
            case .importKeys: "The keys can come from another device."
            }
        }

        /// Nil when this row cannot offer an action.
        var title: String? {
            switch self {
            case .waiting: nil
            case .unable: "Why?"
            case .reveal: "Show Message"
            case .restore: "Restore from Recovery Key…"
            case .importKeys: "Import Keys…"
            }
        }

        /// The widths include a constrained compact line and a wrapped column.
        var width: CGFloat {
            switch self {
            case .waiting, .unable, .restore: 425
            case .reveal: 55
            case .importKeys: 142
            }
        }

        /// The relevant visual role of this row.
        var wraps: Bool { self == .restore || self == .importKeys }
    }

    /// A label in the shared layout's text frame for offscreen rendering.
    private static func label(_ text: String, font: NSFont, ink: NSColor, frame: CGRect) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = ink
        field.frame = frame
        return field
    }

    /// Uses the same top-down coordinates as the transcript.
    private final class Canvas: NSView {
        /// Y increases toward later messages.
        override var isFlipped: Bool { true }
    }
}
