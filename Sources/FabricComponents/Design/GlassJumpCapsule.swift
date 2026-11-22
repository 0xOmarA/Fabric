public import AppKit

/// The shared 28 pt Liquid Glass jump control used above transcripts and in conversation lists.
open class GlassJumpCapsule: NSGlassEffectView {
    /// How the symbol and label run across the capsule.
    nonisolated package enum SymbolPosition {
        /// Before the label, following the reading direction.
        case leading
        /// After the label, following the reading direction.
        case trailing
        /// On the physical left, as on the sidebar's unread-mentions control.
        case left
    }

    /// The native target for pointer, keyboard and accessibility actions.
    package let button: NSButton
    /// The capsule's visible words.
    package let title = NSTextField(labelWithString: "")
    /// The visible symbol, drawn at its native size.
    package let arrow = NSImageView()
    /// The capsule's visual content and full-size native hit target.
    private let content: GlassJumpCapsuleContent
    /// The measured height of the glass.
    package let pillHeight: CGFloat

    /// A retiring capsule still reserves its place until its foreground has faded out.
    private var retirement: Task<Void, Never>?
    /// The host presenting the capsule during its visible and retiring states.
    private weak var presentationHost: NSView?
    /// The key of the capsule's presentation-only opacity animation.
    private static let fadeKey = "jump-capsule-opacity"

    /// Whether the current destination can still be activated.
    package final var isOffered: Bool { !isHidden && button.isEnabled && presentationHost.map { isDescendant(of: $0) } == true }

    /// The C62 horizontal inset around the symbol and words.
    package static let padding = TranscriptOverlayMetrics.unreadPadding
    /// The C62 separation between the symbol and words.
    package static let arrowSpacing = TranscriptOverlayMetrics.unreadActionGap

    /// A jump with the shared layout and an optional host-supplied native button.
    package init(font: NSFont, height: CGFloat, symbolPosition: SymbolPosition, button: NSButton? = nil) {
        if let button {
            self.button = button
        } else {
            let native = NSButton(title: "", target: nil, action: nil)
            native.isBordered = false
            native.isTransparent = true
            native.refusesFirstResponder = false
            self.button = native
        }
        pillHeight = height
        content = GlassJumpCapsuleContent(title: title, arrow: arrow, button: self.button, position: symbolPosition)
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height))
        cornerRadius = height / 2
        if #available(macOS 27.0, *) {
            effectIsInteractive = true
        }
        title.font = font
        title.setAccessibilityElement(false)
        title.cell?.setAccessibilityElement(false)
        arrow.imageScaling = .scaleNone
        arrow.setAccessibilityElement(false)
        arrow.cell?.setAccessibilityElement(false)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        contentView = content
    }

    /// Capsules are built in code only.
    public required init?(coder: NSCoder) { nil }

    /// Fits the caption and artwork, and updates the native button's name.
    package func show(text: String, symbol: NSImage?, spoken: String, toolTip: String, ink: NSColor, fill: NSColor? = nil) {
        title.stringValue = text
        arrow.image = symbol
        button.setAccessibilityLabel(spoken)
        button.cell?.setAccessibilityLabel(spoken)
        button.toolTip = toolTip
        restyle(ink: ink, fill: fill)
        setFrameSize(intrinsicContentSize)
        content.needsLayout = true
    }

    /// Colours the content using the host's current glass appearance.
    package func restyle(ink: NSColor, fill: NSColor?) {
        title.textColor = ink
        arrow.contentTintColor = ink
        if let fill {
            content.wantsLayer = true
            content.layer?.cornerRadius = cornerRadius
            content.layer?.cornerCurve = .continuous
            content.layer?.backgroundColor = fill.cgColor
        } else {
            content.layer?.backgroundColor = nil
        }
    }

    /// Mounts the destination and restores it if a previous removal was still animating.
    package final func offer(in host: NSView, fade: TimeInterval) {
        wantsLayer = true
        let needsMount = !isDescendant(of: host)
        let new = isHidden || needsMount
        presentationHost = host
        let returning = retirement != nil
        retirement?.cancel()
        retirement = nil
        isHidden = false
        button.isEnabled = true
        if needsMount { host.addSubview(self) }
        if new || returning {
            animateOpacity(to: 1, from: new ? 0 : nil, seconds: fade)
        }
    }

    /// Fades the capsule out where it was placed. The host recentres its remaining destinations at completion.
    package final func withdraw(
        fade: TimeInterval, wait: @escaping @MainActor @Sendable () async throws -> Void,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        guard !isHidden, let presentationHost, isDescendant(of: presentationHost), retirement == nil else { return }
        button.isEnabled = false
        animateOpacity(to: 0, from: nil, seconds: fade)
        retirement = ComponentTask.start { [weak self] in
            do {
                try await wait()
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.retirement = nil
            self.removeImmediately()
            completion()
        }
    }

    /// Clears the capsule at once when its entire transcript changes.
    package final func removeImmediately() {
        retirement?.cancel()
        retirement = nil
        button.isEnabled = false
        isHidden = true
        presentationHost = nil
        removeFromSuperview()
        layer?.removeAnimation(forKey: Self.fadeKey)
    }

    /// A retreating visual cannot take the click meant for a remaining destination.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        retirement == nil ? super.hitTest(point) : nil
    }

    /// The authored opacity change, with no implicit position or hit-area animation.
    private func animateOpacity(to opacity: Float, from fixed: Float?, seconds: TimeInterval) {
        guard let layer else { return }
        let start = fixed ?? layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        if seconds > 0 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = start
            fade.toValue = opacity
            fade.duration = seconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: Self.fadeKey)
        } else {
            layer.removeAnimation(forKey: Self.fadeKey)
        }
        CATransaction.commit()
    }

    /// The caption and glyph widths plus even padding.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: content.contentWidth + 2 * Self.padding, height: pillHeight)
    }
}

/// The symbol and caption centred as one line under the native button.
private final class GlassJumpCapsuleContent: NSView {
    /// The caption.
    private let title: NSTextField
    /// The symbol.
    private let arrow: NSImageView
    /// The hit target over both.
    private let button: NSButton
    /// The symbol's position in the caption.
    private let position: GlassJumpCapsule.SymbolPosition

    /// Holds the shared jump's three parts.
    init(title: NSTextField, arrow: NSImageView, button: NSButton, position: GlassJumpCapsule.SymbolPosition) {
        self.title = title
        self.arrow = arrow
        self.button = button
        self.position = position
        super.init(frame: .zero)
        addSubview(title)
        addSubview(arrow)
        addSubview(button)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) { nil }

    /// The caption and artwork width in whole points.
    var contentWidth: CGFloat {
        textSize.width + GlassJumpCapsule.arrowSpacing + arrowSize.width
    }

    /// A box at the symbol's natural size, which includes its alignment insets.
    private var arrowSize: CGSize { arrow.image?.size ?? .zero }

    /// The size of the caption ink. The sidebar keeps its attributed-label baseline.
    private var textSize: CGSize {
        if position == .left {
            let size = title.attributedStringValue.size()
            return CGSize(width: size.width.rounded(.up), height: size.height)
        }
        let size = title.fittingSize
        return CGSize(width: max(0, size.width - 2 * TranscriptOverlayMetrics.labelInset).rounded(.up), height: size.height.rounded(.up))
    }

    /// Centres the ink and the glyph together and overlays the full-width hit target.
    override func layout() {
        super.layout()
        let words = textSize
        let arrowOnLeft = switch position {
        case .leading: userInterfaceLayoutDirection != .rightToLeft
        case .trailing: userInterfaceLayoutDirection == .rightToLeft
        case .left: true
        }
        let inset = ((bounds.width - contentWidth) / 2).rounded(.down)
        let partGap = GlassJumpCapsule.arrowSpacing
        let textX = arrowOnLeft ? bounds.maxX - inset - words.width : bounds.minX + inset
        let arrowX = arrowOnLeft ? textX - partGap - arrowSize.width : textX + words.width + partGap
        title.frame = CGRect(x: textX, y: ((bounds.height - words.height) / 2).rounded(),
                             width: words.width, height: words.height.rounded(.up))
            .insetBy(dx: -TranscriptOverlayMetrics.labelInset, dy: 0)
        arrow.frame = CGRect(x: arrowX, y: ((bounds.height - arrowSize.height) / 2).rounded(),
                             width: arrowSize.width, height: arrowSize.height)
        button.frame = bounds
    }
}
