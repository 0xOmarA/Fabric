public import AppKit

/// The click and accessibility behavior shared by visual tiles and document rows in a file grid.
open class FileEntryCard: NSView {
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

    /// File cards are built with the current item.
    public required init?(coder: NSCoder) { nil }

    /// Uses top-left geometry for label layouts.
    override public var isFlipped: Bool { true }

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
    /// The shared passive play mark.
    private let play: NSView
    /// Gives the shared mark the whole picture area.
    private let placePlay: @MainActor (CGRect) -> Void
    /// Resolves the normal fill, foreground and all three outline roles.
    private let colours: (NSAppearance) -> (fill: NSColor, placeholder: NSColor, edge: NSColor, selected: NSColor, focused: NSColor)
    /// Whether the tile is selected.
    private var selected = false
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
        square.layer?.contentsGravity = .resizeAspectFill
        placeholder.imageScaling = .scaleProportionallyDown
        placeholder.setAccessibilityElement(false)
        placeholder.cell?.setAccessibilityElement(false)
        square.addSubview(placeholder)
        play.isHidden = true
        square.addSubview(play)
        addSubview(square)
        addSubview(actions)
        paint()
    }

    /// A tile requires its external play mark.
    package required init?(coder: NSCoder) { nil }

    /// Resets thumbnail, video affordance and placeholder when a cell is reused.
    package func showPlaceholder(_ image: NSImage?, playable: Bool) {
        square.layer?.contents = nil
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
    package func showSelection(_ selected: Bool, focused: Bool) {
        self.selected = selected
        self.focused = focused
        paint()
    }

    /// The current selection's outline.
    package var edgeColour: CGColor? { square.layer?.borderColor }

    /// The current selection's outline width.
    package var edgeWidth: CGFloat { square.layer?.borderWidth ?? 0 }

    /// Centers the media glyphs and gives the overlay its trailing inset.
    override package func layout() {
        super.layout()
        square.frame = bounds
        let inset = FileEntryMetrics.placeholderInset
        placeholder.frame = bounds.insetBy(dx: bounds.width * inset, dy: bounds.height * inset)
        placePlay(square.bounds)
        let width = actionWidth()
        let gap = FileEntryMetrics.gap
        actions.frame = CGRect(x: max(bounds.width - gap - width, gap), y: gap, width: width, height: actionHeight)
    }

    /// Updates the roles from the current appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The thumbnail uses the native layer's aspect-fill and rounded clip.
    private func paint() {
        let resolved = colours(effectiveAppearance)
        square.layer?.backgroundColor = resolved.fill.cgColor
        // At rest the tile blends into the pane with no keyline, as Slack's.
        square.layer?.borderWidth = selected ? FileEntryMetrics.selectedEdge : 0
        square.layer?.borderColor = (selected ? (focused ? resolved.focused : resolved.selected) : resolved.edge).cgColor
        placeholder.contentTintColor = resolved.placeholder
    }
}
