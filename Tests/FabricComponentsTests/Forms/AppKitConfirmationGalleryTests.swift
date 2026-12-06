import AppKit
import FabricComponents
import Testing

/// The native delete confirmation keeps its preview and action frames aligned as the question and message wrap.
@MainActor
struct AppKitConfirmationGalleryTests {
    /// The action row remains below the shared preview at each of its rendered heights.
    @Test(arguments: ComponentGalleryAppearance.allCases, [18.0, 44.0])
    func previewCapsLongMessagesAndKeepsBothActionsBelow(appearance: ComponentGalleryAppearance, question: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let card = NSView(frame: CGRect(x: 0, y: 0, width: 520, height: 0))
        card.appearance = native
        let cancel = CGSize(width: 100, height: 36)
        let confirm = CGSize(width: 92, height: 36)

        // Act
        let short = AppKitConfirmationLayout(titleInkHeight: 24, questionHeight: question, previewHeight: 64, cancellation: cancel, confirmation: confirm)
        let wrapped = AppKitConfirmationLayout(titleInkHeight: 24, questionHeight: question, previewHeight: 100, cancellation: cancel, confirmation: confirm)
        let long = AppKitConfirmationLayout(titleInkHeight: 24, questionHeight: question, previewHeight: 112, cancellation: cancel, confirmation: confirm)
        card.setFrameSize(CGSize(width: card.bounds.width, height: long.height))

        // Assert
        #expect(long.title == CGRect(x: 24, y: 20.5, width: 436, height: 26))
        #expect(long.sentence == CGRect(x: 24, y: 67, width: 472, height: question))
        #expect(long.preview == CGRect(x: 24, y: 85 + question, width: 472, height: 112))
        #expect(long.close == CGRect(x: 472, y: 18, width: 28, height: 28))
        #expect(long.cancel == CGRect(x: 292, y: 217 + question, width: 100, height: 36))
        #expect(long.delete == CGRect(x: 404, y: 217 + question, width: 92, height: 36))
        #expect(card.bounds.size == CGSize(width: 520, height: 274 + question))
        #expect(wrapped.height - short.height == 36)
        #expect(long.height - wrapped.height == 12)
    }
}

/// Renders the card and its native actions over the scrim.
@MainActor
struct ConfirmationActionGalleryTests {
    /// The quiet and destructive faces retain their dimensions through a press.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func confirmationRetainsItsLayoutDuringPress(appearance: ComponentGalleryAppearance, pressed: Bool) throws {
        // Arrange
        let headline = NSFont.systemFont(ofSize: AppKitConfirmationLayout.headingSize, weight: .black)
        let body = NSFont.systemFont(ofSize: AppKitConfirmationLayout.bodySize)
        let bold = NSFont.systemFont(ofSize: AppKitConfirmationLayout.bodySize, weight: .bold)
        let cancel = AppKitConfirmationButton(title: "Cancel", font: bold, outlined: true, focusInk: { _ in .controlAccentColor }) { _, _, _ in
            ContentButtonColours(fill: .windowBackgroundColor, ink: .labelColor, edge: .separatorColor)
        }
        let confirm = AppKitConfirmationButton(title: "Delete", font: bold, outlined: false, focusInk: { _ in .controlAccentColor }) { _, state, _ in
            ContentButtonColours(fill: state == .pressed ? NSColor.systemRed.blended(withFraction: 0.2, of: .black) : NSColor.systemRed, ink: .white)
        }
        let portrait = NSImageView(image: NSImage(systemSymbolName: "person.crop.square.fill", accessibilityDescription: nil) ?? NSImage())
        let preview = MessageTargetPreviewView(
            MessageTargetPreviewContent(sender: "Mira", time: "9:41", text: "The draft is ready to review."), portrait: portrait,
            fonts: (bold, .systemFont(ofSize: MessageTargetPreviewView.timeSize), body),
            colours: { (.labelColor, .secondaryLabelColor, .separatorColor) })
        let question = "Delete this message? This cannot be undone."
        let parts = AppKitConfirmationLayout(
            titleFont: headline, question: question, questionFont: body, previewHeight: preview.measuredHeight(for: AppKitConfirmationLayout.contentWidth),
            cancellation: cancel.intrinsicContentSize, confirmation: confirm.intrinsicContentSize)
        let card = ConfirmationSample(parts: parts, question: question, fonts: (headline, body))
        let size = CGSize(width: AppKitConfirmationLayout.width + 32, height: parts.height + 32)
        let scrim = AppKitFormSurface(radius: 0) { _ in (NSColor.black.withAlphaComponent(0.5), nil, nil) }
        card.frame = CGRect(x: 16, y: 16, width: AppKitConfirmationLayout.width, height: parts.height)
        confirm.frame = parts.delete
        cancel.frame = parts.cancel
        preview.frame = parts.preview
        card.addSubview(preview)
        card.addSubview(cancel)
        card.addSubview(confirm)
        scrim.addSubview(card)

        // Act
        confirm.highlight(pressed)
        let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in scrim })
        try writeComponentGallery(pixels, named: "confirmation-\(appearance)-\(pressed ? "pressed" : "rest")")

        // Assert
        #expect(confirm.frame.height == 36 && cancel.frame.width >= 80)
        #expect(confirm.faceState == (pressed ? .pressed : .rest))
        #expect(cancel.frame.maxX + 12 == confirm.frame.minX)
        #expect(card.bounds.contains(parts.sentence))
    }
}

/// The gallery places both labels at the production card's drawn frames.
@MainActor
private final class ConfirmationSample: NSView {
    /// The card's measured content.
    private let parts: AppKitConfirmationLayout
    /// The visible question.
    private let question: String
    /// Typography supplied by the caller.
    private let fonts: (NSFont, NSFont)

    /// Creates the card in the same coordinate system as the app's modal.
    init(parts: AppKitConfirmationLayout, question: String, fonts: (NSFont, NSFont)) {
        self.parts = parts
        self.question = question
        self.fonts = fonts
        super.init(frame: .zero)
    }

    /// The gallery creates its own sample.
    required init?(coder: NSCoder) { nil }

    /// Layout runs down from the modal's heading.
    override var isFlipped: Bool { true }

    /// Uses the kit's drawing and appearance roles.
    override func draw(_ dirtyRect: NSRect) {
        parts.draw(
            in: bounds, heading: "Delete message?", question: question, fonts: fonts, fill: .windowBackgroundColor, ink: .labelColor)
    }
}
