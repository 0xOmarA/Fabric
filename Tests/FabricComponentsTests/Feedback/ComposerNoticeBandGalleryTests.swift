import AppKit
import FabricComponents
import Testing

/// The validation and trust context bands under every supported appearance and width.
@MainActor
struct ComposerNoticeBandGalleryTests {
    /// Distinct placements and available actions in the composer.
    enum Variant: CaseIterable, Sendable {
        /// A one-line validation problem.
        case validation
        /// A validation problem with two sentences on separate lines.
        case wrappedValidation
        /// A changed identity with a review link.
        case review
        /// A condition the user can neither fix nor dismiss.
        case passive
        /// Devices with both a details link and dismissal.
        case dismissible

        /// A sentence long enough to exercise the measured wrap independently of production copy.
        var text: String {
            switch self {
            case .validation: "The message is empty."
            case .wrappedValidation: "This message cannot be sent.\nRemove a file and try again."
            case .review: "Identity changed. Verify this person before sending again or choose Send Anyway."
            case .passive: "The server is still looking up devices."
            case .dismissible: "Someone has a device they haven't verified."
            }
        }

        /// The configured width for this appearance.
        var width: CGFloat {
            switch self {
            case .validation, .dismissible: 410
            case .wrappedValidation, .review: 270
            case .passive: 360
            }
        }

        /// The independently measured height of this band, including the edge.
        var height: CGFloat {
            switch self {
            case .validation: 36
            case .wrappedValidation, .passive, .dismissible: 52
            case .review: 100
            }
        }

        /// The link exists only when the corresponding operation can be offered.
        var action: String? {
            switch self {
            case .review: "Review Devices…"
            case .dismissible: "Show Devices…"
            default: nil
            }
        }

        /// A dismissible trust notice keeps the action and the close cell reachable.
        var acceptsDismiss: Bool { self == .dismissible }

        /// Validation shares the band with the trust warning, with its original line limits.
        var isValidation: Bool { self == .validation || self == .wrappedValidation }
    }

    /// The edge follows the band's height and the action either aligns with the first baseline or moves below the text.
    @Test(arguments: Variant.allCases, ComponentGalleryAppearance.allCases)
    func bandKeepsItsEdgeAndUsableControls(_ variant: Variant, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let review = NSButton(title: "", target: nil, action: nil)
        let close = NSButton(title: "Close", target: nil, action: nil)
        let image = NSImage(systemSymbolName: variant.isValidation ? "exclamationmark.triangle.fill" : "exclamationmark.shield", accessibilityDescription: nil)
        let band = ComposerNoticeBand(
            kind: variant.isValidation ? .validation : .trust, inset: 13, image: image, font: .systemFont(ofSize: 13),
            look: { ComposerNoticeBand.Look(fill: .windowBackgroundColor, rule: .separatorColor, glyph: .secondaryLabelColor, text: .labelColor) },
            review: variant.isValidation ? nil : review, close: variant.isValidation ? nil : close)
        let help = variant.acceptsDismiss ? "Only the device owner can verify it." : nil
        band.show(variant.text, help: help, actionTitle: variant.action, dismissible: variant.acceptsDismiss)
        let lineCount = band.lines(forWidth: variant.width)
        let size = CGSize(width: variant.width, height: ComposerNoticeBand.height(lines: lineCount))

        // Act
        let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in band })
        let first = (glyph: band.glyph.frame, text: band.sentence.frame, link: review.frame, close: close.frame)
        let leftBaseline = band.sentence.frame.minY + band.sentence.firstBaselineOffsetFromTop
        band.userInterfaceLayoutDirection = .rightToLeft
        band.layout()
        let titleRect = review.cell?.titleRect(forBounds: review.bounds)
        let titleTop = titleRect.map { review.isFlipped ? $0.minY : review.bounds.maxY - $0.maxY }

        // Assert
        #expect(size.height == variant.height)
        #expect(pixels.pixelsHigh == Int(variant.height * 2))
        #expect(band.rule.frame == CGRect(x: 0, y: variant.height - 1, width: variant.width, height: 1))
        #expect(first.glyph.minX == 13 && first.glyph.width == 16 && first.glyph.height == 16)
        #expect(first.text.minX - first.glyph.maxX == 8)
        #expect(band.glyph.frame.maxX == variant.width - first.glyph.minX)
        #expect(band.sentence.frame.maxX == variant.width - first.text.minX)
        #expect(band.sentence.accessibilityLabel() == variant.text)
        #expect(band.sentence.cell?.accessibilityRole() == .staticText)
        #expect(band.sentence.toolTip == help && band.sentence.cell?.accessibilityHelp() == help)
        #expect(!band.glyph.isAccessibilityElement())
        if !variant.isValidation {
            #expect(review.isHidden == (variant.action == nil))
            #expect(close.isHidden == !variant.acceptsDismiss)
        }
        if let action = variant.action {
            let top = try #require(titleTop)
            #expect(review.title == action)
            #expect(review.frame.maxX == variant.width - first.link.minX)
            if variant == .review {
                #expect(first.link.minY >= first.text.maxY)
            } else {
                #expect(first.link.minX - first.text.maxX == 12)
                #expect(abs(review.frame.minY + top + review.firstBaselineOffsetFromTop - leftBaseline) <= 0.5)
            }
        }
        if variant.acceptsDismiss {
            #expect(band.sentence.maximumNumberOfLines == 0)
            #expect(first.close.maxX == variant.width - 13 && first.close.width == 24)
            #expect(first.close.minX - first.link.maxX == 8)
            #expect(close.frame.maxX == variant.width - first.close.minX)
        }
    }

    /// The recovery action stays inside a narrow validation band beside its wrapping sentence.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func draftReadRetryKeepsAReachableTarget(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        let band = ComposerNoticeBand(
            kind: .validation, inset: 13, image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil),
            font: .systemFont(ofSize: 13), look: { ComposerNoticeBand.Look(fill: .clear, rule: .separatorColor, glyph: .secondaryLabelColor, text: .labelColor) },
            review: retry)
        let width: CGFloat = 224

        // Act
        band.show("Fabric couldn't read your saved draft on this Mac.", actionTitle: "Try Again")
        let height = ComposerNoticeBand.height(lines: band.lines(forWidth: width))
        let picture = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: height), appearance: appearance) { _ in band })
        let reaches = band.bounds.contains(retry.frame) && !retry.isHidden
        let separation = retry.frame.minX - band.sentence.frame.maxX
        band.show("Reading your saved draft…")

        // Assert
        #expect(height == 52 && picture.pixelsWide == 448)
        #expect(reaches && separation == 12)
        #expect(retry.isHidden)
    }
}
