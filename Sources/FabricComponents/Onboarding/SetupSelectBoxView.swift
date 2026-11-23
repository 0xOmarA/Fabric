public import AppKit

/// The region pop-up in Slack's select (DESIGN 3.22.2, 3.22.5; `preferences/007`, `preferences/010`, `preferences/026`):
/// a field's box (`SetupEditorChrome`, 46 pt, focused while the pop-up has the keyboard focus) holding the borderless
/// pop-up, the chosen country in 18 pt `nameText` where a field's text starts, and Slack's chevron in `nameText` at the
/// box's trailing end (`preferences/007` at 2x: its ink 9 pt wide and 10.5 pt in from the edge). A click anywhere in the
/// box opens the menu. The view is the box with the halo's 4 pt around it.
open class SetupSelectBoxView: NSView {
    /// The pop-up inside.
    package let regionMenu: NSPopUpButton
    /// How the box is drawn now.
    package var editorLook: SetupEditorLook = .rest {
        didSet {
            if editorLook != oldValue {
                applyLook()
            }
        }
    }
    /// Resolves the field and select palette in the current appearance and look.
    private let colours: (SetupEditorLook, NSAppearance) -> SetupEditorPalette
    /// The chevron.
    package let chevronImageView = NSImageView()
    /// The fill, edge and halo.
    private let layers: SetupEditorChrome

    /// Keeps the native menu and its title line inside the same measured field chrome.
    package init(
        popUp: NSPopUpButton, chrome: SetupEditorChrome, image: NSImage?, imageTint: NSColor,
        colours: @escaping (SetupEditorLook, NSAppearance) -> SetupEditorPalette
    ) {
        regionMenu = popUp
        self.colours = colours
        layers = chrome
        let haloRoom = 2 * SetupEditorMetrics.halo
        super.init(frame: NSRect(x: 0, y: 0, width: SetupPageMetrics.columnWidth + haloRoom, height: SetupEditorMetrics.height + haloRoom))
        wantsLayer = true
        layers.install(in: layer)
        chevronImageView.image = image
        chevronImageView.contentTintColor = imageTint
        chevronImageView.imageScaling = .scaleNone
        chevronImageView.setAccessibilityElement(false)
        chevronImageView.cell?.setAccessibilityElement(false)
        addSubview(chevronImageView)
        addSubview(popUp)
        applyLook()
    }

    /// Gives the native menu the field's borderless chrome, leaving its focus and choices with the host.
    package static func configureMenu(_ menu: NSPopUpButton, font: NSFont) {
        menu.isBordered = false
        (menu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        menu.focusRingType = .none
        menu.font = font
    }

    /// Boxes are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// The box's rectangle in the view, inside the halo's room.
    var boxRect: CGRect {
        bounds.insetBy(dx: SetupEditorMetrics.halo, dy: SetupEditorMetrics.halo)
    }

    /// The box's frame in the superview.
    package var controlFrame: CGRect {
        frame.insetBy(dx: SetupEditorMetrics.halo, dy: SetupEditorMetrics.halo)
    }

    /// The colour the edge is stroked in now.
    package var borderColour: CGColor? {
        layers.edgeColour
    }

    /// Centres the pop-up's line in the box as a field's, its title where a field's text starts, and the chevron at the
    /// trailing end.
    override public func layout() {
        super.layout()
        let box = boxRect
        let height = ceil(regionMenu.fittingSize.height)
        let chevronSize = chevronImageView.image?.size ?? SetupEditorMetrics.chevronFallback
        chevronImageView.frame = CGRect(
            x: box.maxX - SetupEditorMetrics.chevronInset - chevronSize.width, y: (box.midY - chevronSize.height / 2).rounded(), width: chevronSize.width,
            height: chevronSize.height)
        regionMenu.frame = CGRect(
            x: box.minX + SetupEditorMetrics.inset - SetupEditorMetrics.popupTitleInset, y: (box.minY + (box.height - height) / 2).rounded(),
            width: max(0, chevronImageView.frame.minX - SetupEditorMetrics.popupChevronClearance - box.minX - SetupEditorMetrics.inset + SetupEditorMetrics.popupTitleInset), height: height)
        applyLook()
    }

    /// The pointing hand over the box while a click opens its menu.
    override public func resetCursorRects() {
        if regionMenu.isEnabled {
            addCursorRect(boxRect, cursor: .pointingHand)
        }
    }

    /// A click in the box opens the pop-up's menu.
    override public func mouseDown(with event: NSEvent) {
        guard regionMenu.isEnabled else {
            return
        }
        regionMenu.performClick(nil)
    }

    /// Re-resolves the colours.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The fill, the edge and the halo in the current appearance, the chevron dimmed with the pop-up.
    package func applyLook() {
        guard layer != nil else {
            return
        }
        chevronImageView.alphaValue = regionMenu.isEnabled ? 1 : SetupEditorMetrics.disabledAlpha
        layers.show(box: boxRect, radius: SetupEditorMetrics.radius, bounds: bounds, palette: colours(editorLook, effectiveAppearance))
    }
}
