import AppKit

/// A select box: a button that opens a menu, which VoiceOver should read as a pop-up.
final class SelectBox: NSButton {
    /// A box read as `label`.
    init(label: String) {
        super.init(frame: .zero)
        setAccessibilityRole(.popUpButton)
        self.setAccessibilityLabel(label)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}

/// A smaller select box.
final class SmallSelectBox: SelectBox {
    /// Hides the box.
    func hide() {
        setAccessibilityElement(false)
    }
}

/// A card's rows.
final class CardRows: NSView {
    /// The link button.
    private let link = NSButton(title: "Open", target: nil, action: nil)
    /// The glyph.
    private var glyph: NSImageView?

    /// Rows with a link and a glyph.
    func build(choice: SelectBox, more: NSPopUpButton?) {
        link.setAccessibilityRole(.link)
        let image = NSImageView()
        image.setAccessibilityElement( false )
        glyph = image
        let words = FormKit.label("Name")
        words.setAccessibilityLabel("Room name")
        choice.setAccessibilityRole(.menuButton)
        self.link.setAccessibilityLabel("Open link")
        more?.setAccessibilityLabel("More")
    }
}
