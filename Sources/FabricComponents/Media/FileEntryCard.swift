public import AppKit

/// The click and accessibility behavior shared by visual tiles and document rows in a file grid.
open class FileEntryCard: FlippedProgrammaticView {
    /// Opens the visible file.
    package var open: () -> Void = {}
    /// Supplies the capabilities of the current file to the native context menu.
    package var makeMenu: () -> NSMenu? = { nil }
    /// Supplies the file's explicitly offered accessibility actions.
    package var customActions: () -> [NSAccessibilityCustomAction]? = { nil }
    /// The grid group that lists the entry.
    package var parent: () -> NSView? = { nil }
    /// The overlay of actions available for this card.
    let actions: NSView
    /// The width the current actions require.
    let actionWidth: () -> CGFloat
    /// The overlay's measured height.
    let actionHeight: CGFloat

    /// The control strip belongs to the host item's available actions.
    package init(actions: NSView, actionHeight: CGFloat, actionWidth: @escaping () -> CGFloat) {
        self.actions = actions
        self.actionHeight = actionHeight
        self.actionWidth = actionWidth
        super.init(frame: .zero)
        let click = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked))
        click.numberOfClicksRequired = 2
        addGestureRecognizer(click)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    /// Opens the file on the native gesture.
    @objc private func doubleClicked() { open() }

    /// Gives assistive applications the same open action.
    override public func accessibilityPerformPress() -> Bool {
        open()
        return true
    }

    /// Actions such as Save, Copy Link and Show in Conversation are scoped to the current file.
    override public func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        customActions()
    }

    /// The file appears under the explicit Files group.
    override public func accessibilityParent() -> Any? { parent() ?? super.accessibilityParent() }

    /// Populates the file's current actions when the system asks.
    override public var menu: NSMenu? {
        get { makeMenu() }
        set {}
    }
}

/// The leading photo, missing-media glyph and persistent playable-video mark of a grid tile.
package final class FilePreviewTile: FileEntryCard {
    /// The clip for the picture and play mark.
    private let square = NSView()
    /// What to show before the thumbnail arrives.
    private let placeholder = NSImageView()
    package let filename = NSTextField(labelWithString: "")
    package let metadata = NSTextField(labelWithString: "")
    /// The shared passive play mark.
    private let play: NSView
    /// Gives the shared mark the whole picture area.
    private let placePlay: @MainActor (CGRect) -> Void
    /// Resolves the normal fill, foreground and all three outline roles.
    private let colours: (NSAppearance) -> (fill: NSColor, placeholder: NSColor, edge: NSColor, selected: NSColor, focused: NSColor)
    private var selected = false
    private var hovered = false
    /// Whether the grid holds focus.
    private var focused = false

    /// The shared play mark is visible only when the viewer can open this video.
    package init(
        play: NSView, placePlay: @escaping @MainActor (CGRect) -> Void, actions: NSView, actionHeight: CGFloat, actionWidth: @escaping () -> CGFloat,
        colours: @escaping (NSAppearance) -> (NSColor, NSColor, NSColor, NSColor, NSColor)
    ) {
        self.play = play
        self.placePlay = placePlay
        self.colours = colours
        super.init(actions: actions, actionHeight: actionHeight, actionWidth: actionWidth)
        square.wantsLayer = true
        square.layer?.cornerRadius = FileEntryMetrics.radius
        square.layer?.masksToBounds = true
        square.layer?.contentsGravity = .resizeAspect
        for label in [filename, metadata] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingMiddle
            label.setAccessibilityElement(false)
            label.cell?.setAccessibilityElement(false)
        }
        placeholder.imageScaling = .scaleProportionallyDown
        placeholder.setAccessibilityElement(false)
        placeholder.cell?.setAccessibilityElement(false)
        square.addSubview(placeholder)
        play.isHidden = true
        square.addSubview(play)
        addSubview(square)
        addSubview(filename)
        addSubview(metadata)
        addSubview(actions)
        paint()
    }

    /// Resets thumbnail, video affordance and placeholder when a cell is reused.
    package func showPlaceholder(_ image: NSImage?, playable: Bool, name: String = "", detail: String = "") {
        square.layer?.contents = nil
        filename.stringValue = name
        filename.toolTip = name.isEmpty ? nil : name
        filename.isHidden = name.isEmpty
        metadata.stringValue = detail
        metadata.toolTip = detail.isEmpty ? nil : detail
        metadata.isHidden = detail.isEmpty
        placeholder.image = image
        placeholder.isHidden = playable
        play.isHidden = !playable
        needsLayout = true
    }

    /// A thumbnail supersedes the generic glyph. A playable video keeps its mark.
    package func showThumbnail(_ image: CGImage) {
        square.layer?.contents = image
        placeholder.isHidden = true
    }

    /// Follows the gallery's selection and keyboard focus.
    package func showSelection(_ selected: Bool, focused: Bool, hovered: Bool = false) {
        self.selected = selected
        self.focused = focused
        self.hovered = hovered
        paint()
    }

    /// The current selection's outline.
    package var edgeColour: CGColor? { square.layer?.borderColor }

    /// The current selection's outline width.
    package var edgeWidth: CGFloat { square.layer?.borderWidth ?? 0 }

    /// Centers the media glyphs and gives the overlay its trailing inset.
    override package func layout() {
        super.layout()
        let caption = filename.isHidden ? 0 : FileEntryMetrics.captionHeight
        let gap = FileEntryMetrics.gap
        square.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - caption))
        let alignment: NSTextAlignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        filename.alignment = alignment
        metadata.alignment = alignment
        filename.frame = CGRect(x: 0, y: square.frame.maxY + 5, width: bounds.width, height: 18)
        metadata.frame = CGRect(x: 0, y: filename.frame.maxY, width: bounds.width, height: 16)
        let inset = FileEntryMetrics.placeholderInset
        placeholder.frame = square.bounds.insetBy(dx: square.bounds.width * inset, dy: square.bounds.height * inset)
        placePlay(square.bounds)
        let width = actionWidth()
        actions.frame = CGRect(x: max(bounds.width - gap - width, gap), y: gap, width: width, height: actionHeight)
    }

    /// Updates the roles from the current appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Keep the whole thumbnail in view, with an outline on hover or selection.
    private func paint() {
        let resolved = colours(effectiveAppearance)
        square.layer?.backgroundColor = resolved.fill.cgColor
        // At rest the tile blends into the pane with no keyline, as Slack's.
        square.layer?.borderWidth = selected ? FileEntryMetrics.selectedEdge : (hovered ? FileEntryMetrics.edge : 0)
        square.layer?.borderColor = (selected ? (focused ? resolved.focused : resolved.selected) : resolved.edge).cgColor
        placeholder.contentTintColor = resolved.placeholder
        metadata.textColor = resolved.placeholder
    }
}
