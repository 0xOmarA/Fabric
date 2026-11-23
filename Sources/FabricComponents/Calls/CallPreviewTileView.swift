public import AppKit

/// A [Call tile]: `callSelfView` (200 x 125 pt) with `selfViewRadius` and a 0.5 pt `callTileEdge`, aspect fill
/// (3.25.4). The share preview carries the "Sharing Screen" capsule centred 6 pt inside its top edge: content, not
/// glass, since it is status and holds no control (3.25.6).
open class CallPreviewTileView: NSView {
    /// The tile's size (2.5 `callSelfView`).
    package static var size: CGSize { CallWindowMetrics.tileSize }

    /// The edge, backing and caption roles in the current display appearance.
    private let colours: (NSAppearance) -> (edge: NSColor, fill: NSColor, caption: NSColor, ink: NSColor)
    /// The "Sharing Screen" capsule of the share preview.
    package let sharingCapsule: NSTextField?
    /// The capsule's fill.
    private let sharingFill: NSView?
    /// The picture.
    private var picture: NSView?
    /// The layer of a camera preview, when the picture is one.
    private var pictureLayer: CALayer?

    /// Creates a tile with the optional status caption and semantic colours supplied by the call.
    package init(
        caption: String?, font: NSFont, radius: CGFloat,
        colours: @escaping (NSAppearance) -> (NSColor, NSColor, NSColor, NSColor)
    ) {
        self.colours = colours
        if let caption {
            let words = NSTextField(labelWithString: caption)
            words.font = font
            words.alignment = .center
            sharingCapsule = words
            sharingFill = NSView()
        } else {
            sharingCapsule = nil
            sharingFill = nil
        }
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = CallVisualMetrics.previewEdge
        if let sharingFill, let sharingCapsule {
            sharingFill.wantsLayer = true
            sharingFill.layer?.cornerRadius = CallVisualMetrics.shareCaptionHeight / 2
            addSubview(sharingFill)
            addSubview(sharingCapsule)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        paint()
    }

    /// Tiles are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The tile's name, also its tooltip on a camera tile: Slack names the person when the pointer rests on a tile
    /// (`huddles/020`). The share preview shows its words already.
    override public func setAccessibilityLabel(_ label: String?) {
        super.setAccessibilityLabel(label)
        toolTip = sharingCapsule == nil ? label : nil
    }

    /// No help: the tooltip names the person for the pointer, and VoiceOver reads the name once, as the tile's label, not
    /// again as its help, as AppKit would read a view's tooltip.
    override public func accessibilityHelp() -> String? {
        nil
    }

    /// Shows `view` as the tile's picture, aspect fill.
    package func show(_ view: NSView?) {
        guard view !== picture else {
            return
        }
        picture?.removeFromSuperview()
        pictureLayer?.removeFromSuperlayer()
        pictureLayer = nil
        picture = view
        if let view {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view, positioned: .below, relativeTo: sharingFill)
        }
    }

    /// Shows `layer` (a camera preview) as the tile's picture, aspect fill.
    package func show(layer preview: CALayer?) {
        guard preview !== pictureLayer else {
            return
        }
        picture?.removeFromSuperview()
        picture = nil
        pictureLayer?.removeFromSuperlayer()
        pictureLayer = preview
        if let preview {
            preview.frame = bounds
            preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.insertSublayer(preview, at: 0)
        }
    }

    /// Places the "Sharing Screen" capsule: 20 pt tall, 8 pt side padding, centred 6 pt inside the top edge.
    override public func layout() {
        super.layout()
        guard let sharingCapsule, let sharingFill else {
            return
        }
        let width = ceil(sharingCapsule.fittingSize.width) + 2 * CallVisualMetrics.shareCaptionPadding
        let height = CallVisualMetrics.shareCaptionHeight
        let frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - CallVisualMetrics.shareCaptionInset - height, width: width, height: height)
        sharingFill.frame = frame
        let wordsHeight = ceil(sharingCapsule.fittingSize.height)
        sharingCapsule.frame = CGRect(x: frame.minX, y: frame.midY - wordsHeight / 2, width: width, height: wordsHeight)
    }

    /// Resolves the edge and the capsule fill in the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The edge's and the capsule's colours.
    private func paint() {
        let roles = colours(effectiveAppearance)
        layer?.borderColor = roles.edge.cgColor
        layer?.backgroundColor = roles.fill.cgColor
        sharingFill?.layer?.backgroundColor = roles.caption.cgColor
        sharingCapsule?.textColor = roles.ink
    }
}
