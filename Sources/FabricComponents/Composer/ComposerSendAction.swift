public import AppKit

/// The native Send action follows the editor's sendability and waits for a key window on first click.
open class ComposerSendAction: ContentButtonView {
    /// Resolves the app's idle and ready palettes in the current appearance; the face state is hover or press only while
    /// the draft can be sent, so the gray idle face never reacts (B-112, B-121).
    private let palette: (NSAppearance, Bool, ButtonFaceState) -> ContentButtonColours

    /// The editor currently has content that can be sent.
    package var isTinted = false {
        didSet {
            if isTinted != oldValue { refresh() }
        }
    }

    /// Puts the Send control on the shared native content button.
    package init(image: NSImage?, label: String, titleFont: NSFont? = nil, palette: @escaping (NSAppearance, Bool, ButtonFaceState) -> ContentButtonColours) {
        self.palette = palette
        super.init(
            titleFont.map { .title(label, $0) } ?? .icon(image, label),
            metrics: ContentButtonMetrics(
                height: ComposerToolbarMetrics.sendSize.height, radius: ComposerToolbarMetrics.sendRadius,
                padding: titleFont == nil ? 0 : 10, outlineWidth: 0, fixedWidth: titleFont == nil ? ComposerToolbarMetrics.sendSize.width : nil),
            reach: .shared,
            palette: ContentButtonPalette { appearance, _, _ in
                palette(appearance, false, .rest)
            }
        )
        setButtonType(.momentaryChange)
        refresh()
    }

    /// The Send control is installed in code.
    public required init?(coder: NSCoder) { nil }

    /// A real press of this momentary-change button toggles the cell's highlight, not `highlight(_:)`: the face follows
    /// it, so Send shows its pressed green while held and drops it when the pointer is dragged off (B-112, rule 6).
    override public var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue { highlight(isHighlighted) }
        }
    }

    /// Whether the face is following the cell, so the highlight it sets does not come back here.
    private var followingCell = false

    /// AppKit clears a press dragged off the button on its cell, not through `isHighlighted`: the face follows the cell
    /// too, so it drops the pressed green while the pointer is outside and takes it again on the way back (rule 6).
    override public func updateCell(_ cell: NSCell) {
        super.updateCell(cell)
        guard !followingCell, cell.isHighlighted != isTrackingPress else { return }
        followingCell = true
        defer { followingCell = false }
        highlight(cell.isHighlighted)
    }

    /// The activation click never sends to the conversation.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Native accessibility answers whether Send was available at press time, before the action empties the editor.
    /// The send runs on the next turn of the main queue: sending empties the editor and turns Send off, and AppKit
    /// reads the element again before it answers the assistive client, so a send inside the press was answered as
    /// unsupported (AXError -25205) although the message went out (row B30, 2026-11-23).
    override public func accessibilityPerformPress() -> Bool {
        guard isEnabled, isAccessibilityEnabled() else { return false }
        DispatchQueue.main.async { [weak self] in
            self?.performClick(nil)
        }
        return true
    }

    /// Rotates the native plane glyph to the measured right-pointing orientation.
    package static func rightPointingPlane(_ symbol: NSImage) -> NSImage {
        let side = ComposerToolbarMetrics.sendCanvas
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: -.pi / 4)
            symbol.draw(in: CGRect(x: -symbol.size.width / 2, y: -symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Applies the same sendability to the painted state and accessibility.
    private func refresh() {
        let tinted = isTinted
        let palette = palette
        setAccessibilityEnabled(tinted)
        setColours { appearance, state, _ in
            palette(appearance, tinted, tinted ? state : .rest)
        }
    }
}
