package import AppKit
internal import FabricComponents
internal import QuartzCore

/// Glass views inside a glass container are drawn by the container whatever their `isHidden` says, so the call
/// surfaces add and remove them instead of hiding them.
@MainActor
enum GlassPresence {
    /// Puts `view` in `parent` when `shown`, at the top of its siblings, and takes it out otherwise.
    static func set(_ view: NSView, shown: Bool, in parent: NSView) {
        let present = parent.subviews.contains(view)
        if shown && !present {
            parent.addSubview(view)
        } else if !shown && present {
            view.removeFromSuperview()
        }
    }

    /// Whether `view` is in `parent`.
    static func isShown(_ view: NSView, in parent: NSView) -> Bool {
        parent.subviews.contains(view)
    }
}

/// The type sizes of the call surfaces (DESIGN.md 3.25.2 to 3.25.6).
nonisolated enum CallType {
    /// The ended window's name: 17 pt Bold.
    static var windowName: NSFont { FabricFont.font(size: 17, weight: .bold, design: .standard) }
    /// The status pill and the ended window's reason: 12 pt Semibold with tabular digits.
    static var status: NSFont { FabricFont.font(size: 12, weight: .semibold, design: .monospacedDigits) }
    /// The held label over the stage: 22 pt Bold.
    static var held: NSFont { FabricFont.font(size: 22, weight: .bold, design: .standard) }
    /// A key of the call's keypad: 22 pt Regular with digits of one width.
    static var keypadKey: NSFont { FabricFont.font(size: 22, weight: .regular, design: .monospacedDigits) }
    /// The ring mirror's sentence: 15 pt, the caller's name in Bold.
    static var mirrorSentence: NSFont { FabricFont.font(size: RingInvitationMetrics.typeSize, weight: .regular, design: .standard) }
    /// The ring mirror's caller: 15 pt Bold.
    static var mirrorName: NSFont { FabricFont.font(size: RingInvitationMetrics.typeSize, weight: .bold, design: .standard) }
    /// The docked bar's title: 17 pt Bold.
    static var dockTitle: NSFont { FabricFont.font(size: 17, weight: .bold, design: .standard) }
    /// The "Sharing Screen" capsule: 12 pt Semibold.
    static var sharing: NSFont { FabricFont.font(size: 12, weight: .semibold, design: .standard) }
}

/// The identifiers through which the call surfaces name their design regions (DESIGN.md 5.5: `fabric.design.<region>`),
/// so `GlassAudit` reads each glass host by region.
nonisolated enum CallRegion {
    /// The large window's control row and title (`call-controls`).
    static let controls = NSUserInterfaceItemIdentifier("fabric.design.call-controls")
    /// The small window's control row (`call-audio-controls`).
    static let audioControls = NSUserInterfaceItemIdentifier("fabric.design.call-audio-controls")
    /// The ended window's Close and Call Back (`call-ended-actions`).
    static let endedActions = NSUserInterfaceItemIdentifier("fabric.design.call-ended-actions")
    /// The ring mirror (`ring-mirror`).
    static let ringMirror = NSUserInterfaceItemIdentifier("fabric.design.ring-mirror")
    /// The docked call bar at the foot of the main window (`call-capsule`).
    static let callCapsule = NSUserInterfaceItemIdentifier("fabric.design.call-capsule")
}

/// A [Call tile]: `callSelfView` (200 x 125 pt) with `selfViewRadius` and a 0.5 pt `callTileEdge`, aspect fill
/// (3.25.4). The share preview carries the "Sharing Screen" capsule centred 6 pt inside its top edge: content, not
/// glass, since it is status and holds no control (3.25.6).
package final class CallTileView: NSView {
    /// The tile's size (2.5 `callSelfView`).
    package static var size: CGSize { CallWindowLayout.tileSize }

    /// Which tile.
    package let kind: CallTile
    /// The "Sharing Screen" capsule of the share preview.
    package let sharingCapsule: NSTextField?
    /// The capsule's fill.
    private let sharingFill: NSView?
    /// The picture.
    private var picture: NSView?
    /// The layer of a camera preview, when the picture is one.
    private var pictureLayer: CALayer?

    /// A tile of `kind`.
    init(kind: CallTile) {
        self.kind = kind
        switch kind {
        case .sharePreview:
            let words = NSTextField(labelWithString: CallStrings.sharingScreen)
            words.font = CallType.sharing
            words.textColor = FabricColor.color(.glassLabel)
            words.alignment = .center
            sharingCapsule = words
            sharingFill = NSView()
        case .selfCamera, .peerCamera:
            sharingCapsule = nil
            sharingFill = nil
        }
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric[.selfViewRadius]
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        if let sharingFill, let sharingCapsule {
            sharingFill.wantsLayer = true
            sharingFill.layer?.cornerRadius = 10
            addSubview(sharingFill)
            addSubview(sharingCapsule)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        switch kind {
        case .selfCamera: setAccessibilityLabel(CallStrings.yourCamera)
        case .sharePreview: setAccessibilityLabel(CallStrings.sharingScreen)
        case .peerCamera: break
        }
        paint()
    }

    /// Tiles are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The tile's name, also its tooltip on a camera tile: Slack names the person when the pointer rests on a tile
    /// (`huddles/020`). The share preview shows its words already.
    override package func setAccessibilityLabel(_ label: String?) {
        super.setAccessibilityLabel(label)
        toolTip = kind == .sharePreview ? nil : label
    }

    /// No help: the tooltip names the person for the pointer, and VoiceOver reads the name once, as the tile's label, not
    /// again as its help, as AppKit would read a view's tooltip.
    override package func accessibilityHelp() -> String? {
        nil
    }

    /// Shows `view` as the tile's picture, aspect fill.
    func show(_ view: NSView?) {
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
    func show(layer preview: CALayer?) {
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
    override package func layout() {
        super.layout()
        guard let sharingCapsule, let sharingFill else {
            return
        }
        let width = ceil(sharingCapsule.fittingSize.width) + 16
        let height: CGFloat = 20
        let frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - 6 - height, width: width, height: height)
        sharingFill.frame = frame
        let wordsHeight = ceil(sharingCapsule.fittingSize.height)
        sharingCapsule.frame = CGRect(x: frame.minX, y: frame.midY - wordsHeight / 2, width: width, height: wordsHeight)
    }

    /// Resolves the edge and the capsule fill in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The edge's and the capsule's colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = FabricColor.color(.callTileEdge).cgColor
            layer?.backgroundColor = FabricColor.color(.callStage).cgColor
            sharingFill?.layer?.backgroundColor = FabricColor.color(.mediaDim).cgColor
        }
    }
}

/// One of the video window's two `mediaDim` scrims: 120 pt along the bottom and 64 pt along the top, from `mediaDim` at
/// the edge to clear, shown with the controls so the light glyphs and the name keep their contrast over a bright frame
/// (3.25.4, 2.9.7 rule 12).
final class ScrimView: NSView {
    /// Which edge the scrim darkens.
    enum Edge {
        /// The window's bottom edge.
        case bottom
        /// The window's top edge.
        case top
    }

    /// The edge.
    private let edge: Edge
    /// The gradient.
    private let gradient = CAGradientLayer()

    /// A scrim along `edge`.
    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(gradient)
        gradient.startPoint = CGPoint(x: 0.5, y: edge == .bottom ? 0 : 1)
        gradient.endPoint = CGPoint(x: 0.5, y: edge == .bottom ? 1 : 0)
        setAccessibilityElement(false)
        paint()
    }

    /// Scrims are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The gradient fills the scrim.
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    /// Resolves `mediaDim` in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The gradient's colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dim = FabricColor.color(.mediaDim)
            gradient.colors = [dim.cgColor, dim.withAlphaComponent(0).cgColor]
        }
    }

    /// The scrim takes no clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
