internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// The foreword and the measured row use exactly the same breakpoints, including in a split conversation.
nonisolated struct IntroSetupCard: Equatable {
    let step: IntroSetup
    let frame: CGRect

    static func layout(_ steps: [IntroSetup], x: CGFloat, after bottom: CGFloat, width: CGFloat, compact: Bool) -> [Self] {
        guard !steps.isEmpty else { return [] }
        let gap: CGFloat = 16
        let y = (bottom + 16).rounded(.up)
        let available = ((width + gap) / CGFloat(steps.count) - gap).rounded(.down)
        if available < 140 {
            return steps.enumerated().map { index, step in
                Self(step: step, frame: CGRect(x: x, y: y + 52 * CGFloat(index), width: max(0, width), height: 44))
            }
        }
        let side = min(available, 180)
        return steps.enumerated().map { index, step in
            Self(step: step, frame: CGRect(x: x + CGFloat(index) * (side + gap), y: y, width: side, height: compact ? 44 : 231))
        }
    }
}

/// Illustrated room setup control. Only the drawing lifts on hover, so its hit area stays still at the lower edge.
final class IntroSetupButton: KeyStopButton, PointerHoverable {
    let step: IntroSetup
    private let hover = PointerHover(animates: false)
    private let artwork: NSImage?
    private let label: String
    private var hovered = false
    var motion = MotionSetting.standard {
        didSet { if motion != oldValue { updateLift(animated: false) } }
    }

    override var isFlipped: Bool { true }

    init(step: IntroSetup) {
        self.step = step
        label = step == .invite ? L10n.detailsAddPeople() : L10n.detailsAddTopic()
        let resource = step == .invite ? "intro-people" : "intro-topic"
        artwork = SymbolCatalogue.bundle?.image(forResource: NSImage.Name(resource))
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("fabric.part." + resource)
        title = ""
        isBordered = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        activatesFocusedReturn = true
        setVoiceOverLabel(label)
        hover.install(on: self)
    }

    required init?(coder: NSCoder) { nil }

    func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
        needsDisplay = true
        updateLift(animated: motion == .standard)
    }

    private func updateLift(animated: Bool) {
        guard let layer else { return }
        let lift = hovered && motion == .standard
        let old = layer.presentation()?.transform ?? layer.transform
        let end = CATransform3DMakeTranslation(0, lift ? -4 : 0, 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = end
        layer.shadowOpacity = hovered ? 0.08 : 0
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowRadius = 6
        if animated {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: old)
            move.toValue = NSValue(caTransform3D: end)
            move.duration = 0.3
            move.timingFunction = CAMediaTimingFunction(name: .default)
            layer.add(move, forKey: "lift")
        } else {
            layer.removeAnimation(forKey: "lift")
        }
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        let dark = appearance.isDark
        let fill: UInt32 = switch (step, dark) {
        case (.invite, true): 0x200221
        case (.topic, true): 0x03313A
        case (.invite, false): 0xF5EBF7
        case (.topic, false): 0xE4F6F6
        }
        let compact = bounds.height < 100
        let radius: CGFloat = compact ? 8 : 12
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        SRGBValue(hex: fill).color.setFill()
        frame.fill()
        let ink = FabricColor.color(.bodyText)
        let strong = appearance.isHighContrast || hovered && motion == .reduced
        ink.withAlphaComponent(strong ? 0.75 : 0.15).setStroke()
        frame.stroke()
        NSGraphicsContext.saveGraphicsState()
        frame.addClip()
        let font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        let y = compact ? (bounds.height - 19) / 2 : 17
        (label as NSString).draw(in: CGRect(x: 12, y: y, width: max(0, bounds.width - 24), height: 23),
            withAttributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
        if !compact, let artwork {
            let height = bounds.width * artwork.size.height / artwork.size.width
            artwork.draw(in: CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if isHighlighted {
            ink.withAlphaComponent(0.09).setFill()
            frame.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
