import AppKit
import FabricComponents
import Testing

/// New Message's recipient caption aligns with the native input in all appearances.
@MainActor
struct NewMessageHeaderGalleryTests {
    /// A114: the caption and placeholder share a size and a baseline.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func recipientCaptionAndPlaceholderShareABaseline(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let overlay = NewMessageOverlayView()
        let header = NewMessageOverlayView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.wantsLayer = true
        let title = NSTextField(labelWithString: "New Message")
        title.font = .systemFont(ofSize: 20, weight: .bold)
        let label = NSTextField(labelWithString: "To:")
        label.textColor = .secondaryLabelColor
        let input = NSTextField(string: "")
        input.isBordered = false
        input.drawsBackground = false
        let font = NSFont.systemFont(ofSize: 18)
        input.font = font
        input.placeholderString = "Name or Matrix ID"
        label.font = font
        let divider = NSBox()
        divider.boxType = .separator
        let notice = NSTextField(labelWithString: "")
        notice.isHidden = true
        let suggestions = NSView()
        suggestions.heightAnchor.constraint(equalToConstant: 0).isActive = true
        let end = NewMessageHeader.attach(
            header: header, to: overlay, title: title, recipientLabel: label, recipients: input, divider: divider, notice: notice,
            suggestions: suggestions, suggestionsGap: 0, suggestionsOverhang: 0)
        end.isActive = true
        input.heightAnchor.constraint(equalToConstant: PeopleTokenLayout.height).isActive = true

        // Act
        let image = try #require(ComponentGallery.bitmap(size: CGSize(width: 420, height: 80), appearance: appearance) { appearance in
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                header.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            return overlay
        })
        try FrameGalleryPicture.write(image, named: "new-message-recipient-baseline-\(appearance)")
        let labelBaseline = label.alignmentRect(forFrame: label.frame).minY + label.firstBaselineOffsetFromTop
        let inputBaseline = input.alignmentRect(forFrame: input.frame).minY + input.firstBaselineOffsetFromTop

        // Assert
        #expect(!label.frame.isEmpty && !input.frame.isEmpty)
        #expect(label.font == input.font)
        #expect(abs(labelBaseline - inputBaseline) <= 0.5)
    }
}
