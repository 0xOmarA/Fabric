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

    /// A compact reveal keeps space for the link, while history wraps and aligns its remedy with the relevant baseline.
    @Test(arguments: Case.allCases, ComponentGalleryAppearance.allCases)
    func noticesKeepTheirWordsAndRemediesInTheColumn(_ state: Case, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let wordsFont = NSFont.systemFont(ofSize: 13)
        let actionFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let notice = TranscriptNoticeLayout(
            text: state.text, title: state.title, textFont: wordsFont, linkFont: actionFont,
            width: state.width, flow: state.wraps ? .wrapped : .compact(height: 18))
        let mark = TranscriptNoticeLayout.mark(at: .zero)

        // Act
        let pixels = try #require(ComponentGallery.bitmap(
            size: CGSize(width: state.width, height: notice.height + 2), appearance: appearance
        ) { _ in
            let view = Canvas()
            for line in notice.lines {
                view.addSubview(Self.label(line.text, font: wordsFont, ink: .secondaryLabelColor, frame: line.frame.offsetBy(dx: 0, dy: 2)))
            }
            if let link = notice.link {
                view.addSubview(Self.label(link.title, font: actionFont, ink: .linkColor, frame: link.frame.offsetBy(dx: 0, dy: 2)))
            }
            return view
        })

        // Assert
        #expect(pixels.pixelsWide == Int(state.width * 2))
        #expect(mark == CGRect(x: 0, y: 3, width: 16, height: 16))
        #expect(notice.lines.map(\.text).joined(separator: " ") == state.text)
        #expect(notice.lines.allSatisfy { $0.frame.maxX <= state.width })
        #expect(notice.link?.title == state.title)
        if let link = notice.link {
            #expect(link.frame.maxX <= state.width)
            let last = try #require(notice.lines.last)
            switch state {
            case .unable:
                #expect(link.frame.minX == last.frame.maxX + 8)
                #expect(link.frame.minY == -1.5 && link.frame.height == 20)
            case .reveal:
                #expect(last.frame.width == 0 && link.frame.width == state.width)
                #expect(link.frame.minX == 0)
            case .restore:
                let wordsWidth = ceil((last.text as NSString).size(withAttributes: [.font: wordsFont]).width)
                #expect(link.frame.minX == wordsWidth + 9)
                #expect(link.baseline == last.baseline && notice.height == 22)
            case .importKeys:
                #expect(link.frame.minX == 0 && link.frame.minY == last.frame.maxY)
                #expect(link.baseline.map { $0 - 22 } == last.baseline)
                #expect(notice.height == link.frame.maxY)
            case .waiting:
                Issue.record("The waiting state has no action.")
            }
        } else {
            #expect(notice.lines.first?.frame.width == state.width && notice.height == 18)
        }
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
