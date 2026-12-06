import AppKit
import FabricComponents
import Testing

/// New Message's recipient caption aligns with the native input in all appearances.
@MainActor
struct NewMessageHeaderGalleryTests {
    /// The smaller caption and the placeholder still share a baseline.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func recipientCaptionAndPlaceholderShareABaseline(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let overlay = NewMessageOverlayView()
        let header = NewMessageOverlayView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.wantsLayer = true
        let title = NSTextField(labelWithString: "New Message")
        title.font = .systemFont(ofSize: 20, weight: .bold)
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        let label = NSTextField(labelWithString: "To:")
        label.textColor = .secondaryLabelColor
        let input = NSTextField(string: "")
        input.isBordered = false
        input.drawsBackground = false
        let font = NSFont.systemFont(ofSize: 15)
        input.font = font
        input.placeholderString = "Name or Matrix ID"
        label.font = .systemFont(ofSize: 13)
        let divider = NSBox()
        divider.boxType = .separator
        let notice = NSTextField(labelWithString: "")
        notice.isHidden = true
        let suggestions = NSView()
        suggestions.heightAnchor.constraint(equalToConstant: 0).isActive = true
        let end = NewMessageHeader.attach(
            header: header, to: overlay, title: title, titleRule: NSBox(), cancel: cancel, recipientLabel: label, recipients: input, divider: divider, notice: notice,
            suggestions: suggestions, suggestionsGap: 0, suggestionsOverhang: 0)
        end.isActive = true
        input.heightAnchor.constraint(equalToConstant: PeopleTokenLayout.compactHeight).isActive = true

        // Act
        let image = try #require(ComponentGallery.bitmap(size: CGSize(width: 420, height: 84), appearance: appearance) { appearance in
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
        #expect(label.font?.pointSize == 13 && input.font?.pointSize == 15)
        #expect(abs(labelBaseline - inputBaseline) <= 0.5)
    }

    /// Owner report 16: while the recipient entry is edited, its text and caret sit on the line its resting placeholder
    /// draws on, in the middle of the 32 pt token row.
    @Test func recipientEntryTypesOnThePlaceholderLineInTheMiddleOfItsRow() throws {
        // Arrange
        let width: CGFloat = 240
        let host = NewMessageOverlayView(frame: CGRect(x: 0, y: 0, width: width, height: PeopleTokenLayout.height))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        let font = NSFont.systemFont(ofSize: 18)
        let input = NSTextField(string: "")
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = font
        input.textColor = .black
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = true
        input.placeholderAttributedString = NSAttributedString(string: "Ho", attributes: [.font: font, .foregroundColor: NSColor.black])
        host.addSubview(input)
        let unbounded = CGRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let line = ceil(try #require(input.cell).cellSize(forBounds: unbounded).height)
        input.frame = PeopleTokenLayout.arrange(chipWidths: [], editorTextWidth: 0, editorHeight: line, in: width).field
        let resting = try #require(GalleryInk.verticalExtent(of: host))

        // Act
        try #require(window.makeFirstResponder(input))
        let editor = try #require(input.currentEditor() as? NSTextView)
        editor.insertionPointColor = .clear
        editor.insertText("Ho", replacementRange: editor.selectedRange())
        host.layoutSubtreeIfNeeded()
        let typed = try #require(GalleryInk.verticalExtent(of: host))
        editor.insertionPointColor = .black
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let layout = try #require(editor.value(forKey: "layoutManager") as? NSLayoutManager)
        let container = try #require(layout.textContainers.first)
        let caretLine = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
        let caret = host.convert(caretLine.offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y), from: editor)

        // Assert
        let row = PeopleTokenLayout.height / 2
        #expect(abs(typed.top - resting.top) <= 0.5 && abs(typed.bottom - resting.bottom) <= 0.5, "typed \(typed), resting \(resting)")
        #expect(abs((resting.top + resting.bottom) / 2 - row) <= 1, "resting ink \(resting) in a \(PeopleTokenLayout.height) pt row")
        #expect(caret.minY >= 0 && caret.maxY <= PeopleTokenLayout.height && abs(caret.midY - row) <= 1.5, "caret \(caret)")
    }
}
