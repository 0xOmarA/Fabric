public import AppKit

/// Fits the native recipient field inside the measured C69 face in room forms.
open class RecipientFieldChrome: FlippedProgrammaticView {
    /// The room forms put this much space before their token field.
    private static let leading: CGFloat = 6
    /// The trailing edge leaves room for the token's Remove action.
    private static let trailing: CGFloat = 8
    /// Tokens with several lines retain the same clearance above and below.
    private static let verticalInset: CGFloat = 6
    /// The space the native layout reserves on every side for focus.
    private static let haloInset = ComposerFieldMetrics.halo

    /// The face beneath the live recipient editor.
    private let plate: ComposerSurfacePlate
    /// The outside focus indicator shares the main composer's four-point geometry.
    private let halo: ComposerFocusRingView
    /// Resolves the existing room-form roles for the focused and resting plate.
    private let palette: (Bool) -> (fill: NSColor?, edge: NSColor?)
    /// The editor's focus halo closes while its suggestions cover the lower edge.
    package var showsHalo = false {
        didSet {
            guard showsHalo != oldValue else { return }
            halo.isHidden = !showsHalo
            plate.needsDisplay = true
        }
    }

    /// Bound the recipient rows independently of the suggestion list and footer.
    package static func viewport(for recipients: NSView, trailing: CGFloat = 0) -> NSScrollView {
        let viewport = NSScrollView()
        viewport.translatesAutoresizingMaskIntoConstraints = false
        viewport.drawsBackground = false
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.scrollerStyle = .overlay
        viewport.verticalScrollElasticity = .none
        let document = FlippedContainerView()
        document.translatesAutoresizingMaskIntoConstraints = false
        viewport.documentView = document
        recipients.translatesAutoresizingMaskIntoConstraints = false
        recipients.setContentCompressionResistancePriority(.required, for: .vertical)
        document.addSubview(recipients)
        let fit = viewport.heightAnchor.constraint(equalTo: document.heightAnchor)
        fit.priority = NSLayoutConstraint.Priority(749)
        NSLayoutConstraint.activate([
            fit,
            document.leadingAnchor.constraint(equalTo: viewport.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: viewport.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: viewport.contentView.topAnchor),
            recipients.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            recipients.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -trailing),
            recipients.topAnchor.constraint(equalTo: document.topAnchor),
            recipients.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        return viewport
    }

    /// Installs the field's live native editor and its chrome in one layout.
    package init(
        input: NSView, minimumHeight: CGFloat, palette: @escaping (Bool) -> (fill: NSColor?, edge: NSColor?), haloInk: @escaping () -> NSColor
    ) {
        self.palette = palette
        plate = ComposerSurfacePlate(radius: TextFieldChromeVariant.radius) { palette(false) }
        halo = ComposerFocusRingView(colour: haloInk)
        super.init(frame: .zero)
        plate.colours = { [weak self] in
            guard let self else { return (nil, nil) }
            return self.palette(self.showsHalo)
        }
        translatesAutoresizingMaskIntoConstraints = false
        halo.isHidden = true
        input.translatesAutoresizingMaskIntoConstraints = false
        addSubview(halo)
        addSubview(plate)
        addSubview(input)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight),
            input.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            input.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailing),
            input.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInset),
            input.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalInset),
        ])
    }

    /// Form stacks position the visible face, leaving room for its focus indicator.
    override public var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Self.haloInset, left: Self.haloInset, bottom: Self.haloInset, right: Self.haloInset)
    }

    /// The halo occupies only the area outside the measured face.
    override public func layout() {
        super.layout()
        let inset = ComposerFieldMetrics.halo
        plate.frame = bounds.insetBy(dx: inset, dy: inset)
        halo.frame = bounds
    }
}
