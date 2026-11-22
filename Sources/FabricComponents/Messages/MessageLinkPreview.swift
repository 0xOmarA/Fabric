public import AppKit

/// The appearance and text attached to the measured card (DESIGN C42).
package struct LinkPreviewInk {
    /// The site name in the type measured by the layout.
    package let site: NSAttributedString
    /// The linked page's title, when supplied.
    package let title: NSAttributedString?
    /// The linked page's summary, when supplied.
    package let summary: NSAttributedString?
    /// The preview's optional picture.
    package let image: CGImage?
    /// The card's fill.
    package let fill: NSColor
    /// The card's hairline edge.
    package let edge: NSColor
    /// The background of the picture's crop.
    package let skeleton: NSColor

    /// Supplies the colour and image currently shown for the measured card.
    package init(
        site: NSAttributedString, title: NSAttributedString?, summary: NSAttributedString?, image: CGImage?,
        fill: NSColor, edge: NSColor, skeleton: NSColor
    ) {
        self.site = site
        self.title = title
        self.summary = summary
        self.image = image
        self.fill = fill
        self.edge = edge
        self.skeleton = skeleton
    }
}

/// The native C42 link preview, with its image and Hide Preview control measured with the card.
open class MessageLinkPreview: NSView {
    /// The card's hairline and its picture's cropped corners.
    private static let border: CGFloat = 1
    /// The radius of the image's inset rectangle.
    private static let pictureRadius: CGFloat = 6
    /// The site name.
    private let site = NSTextField(labelWithString: "")
    /// The linked page's title.
    private let title = NSTextField(labelWithString: "")
    /// The linked page's description.
    private let summary = NSTextField(labelWithString: "")
    /// A native image layer, also the geometry the host uses for Open Picture.
    package let picture = NSView()
    /// The last measured geometry and ink shown.
    private var measured: LinkPreviewLayout?
    /// The palette is re-resolved when the same preview changes appearance.
    private var palette: (fill: NSColor, edge: NSColor, skeleton: NSColor)?
    /// The window's control for the local Hide Preview action.
    private let hideControl: NSButton
    /// Resolves the control's icon once it is needed.
    private let hideSymbol: () -> NSImage?

    /// Builds the face using the named C42 media corner radius.
    package init(frame: CGRect, radius: CGFloat, hideControl: NSButton, hideSymbol: @escaping () -> NSImage?) {
        self.hideControl = hideControl
        self.hideSymbol = hideSymbol
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = Self.border
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        for (index, label) in [site, title, summary].enumerated() {
            label.isEditable = false
            label.isSelectable = false
            label.drawsBackground = false
            label.isBordered = false
            label.cell?.truncatesLastVisibleLine = true
            label.cell?.wraps = true
            label.maximumNumberOfLines = index + 1
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        picture.wantsLayer = true
        picture.layer?.cornerRadius = Self.pictureRadius
        picture.layer?.cornerCurve = .continuous
        picture.layer?.masksToBounds = true
        picture.layer?.contentsGravity = .resizeAspectFill
        picture.setAccessibilityElement(false)
        addSubview(picture)
        hideControl.isBordered = false
        hideControl.title = ""
        hideControl.imagePosition = .imageOnly
        addSubview(hideControl)
    }

    /// The component's callers construct it in code.
    public required init?(coder: NSCoder) { nil }

    /// The frames follow the card's top edge.
    public override var isFlipped: Bool { true }

    /// Installs text and pixels for an existing measurement.
    package func show(_ layout: LinkPreviewLayout, ink: LinkPreviewInk) {
        measured = layout
        site.attributedStringValue = ink.site
        show(ink.title, in: title)
        show(ink.summary, in: summary)
        picture.isHidden = ink.image == nil
        picture.layer?.contents = ink.image
        palette = (ink.fill, ink.edge, ink.skeleton)
        applyColours()
        needsLayout = true
    }

    /// Applies the same palette when a preview remains installed through an appearance change.
    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Resolves the panel and the image background in AppKit's current drawing appearance.
    private func applyColours() {
        guard let palette else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = palette.fill.cgColor
            layer?.borderColor = palette.edge.cgColor
            picture.layer?.backgroundColor = palette.skeleton.cgColor
        }
    }

    /// Releases the decoded picture when the host reuses the card.
    package func clearPicture() {
        picture.layer?.contents = nil
        picture.isHidden = true
    }

    /// Hide Preview stays reachable, and its glyph appears when the link is hovered or the control is focused.
    package func updateHideControl(hovered: Bool, focused: Bool) {
        hideControl.image = hovered || focused ? hideSymbol() : nil
    }

    /// The direction changed, so the button, text and image mirror together.
    public override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsLayout = true }
    }

    /// Repositions the parts using the direction set by the host row.
    public override func layout() {
        super.layout()
        guard let measured else { return }
        let direction = userInterfaceLayoutDirection
        site.frame = measured.frame(measured.site, direction: direction)
        title.frame = measured.frame(measured.title, direction: direction)
        summary.frame = measured.frame(measured.summary, direction: direction)
        picture.frame = measured.frame(measured.image, direction: direction)
        hideControl.frame = measured.frame(measured.hide, direction: direction)
    }

    /// Installs an attributed value and hides an absent line.
    private func show(_ text: NSAttributedString?, in label: NSTextField) {
        label.isHidden = text == nil
        label.attributedStringValue = text ?? NSAttributedString(string: "")
    }
}
