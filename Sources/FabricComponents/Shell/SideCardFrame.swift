package import AppKit

/// The right-hand card's shared view frame (DESIGN 3.3.3, C30): a header, fixed body, and optional footer.
package final class SideCardFrame: NSView {
    /// The card's content remains mounted while headers and footers change.
    private let content: NSView
    /// The ordinary title and close header supplied by the shell.
    private let defaultHeader: NSView
    /// The ordinary header's measured height.
    private let defaultHeaderHeight: CGFloat
    /// A header supplied by the active card, rendered inside the same frame.
    private var header: NSView?
    /// A model-owned action area such as the thread composer.
    private var footer: NSView?
    /// The default header height is used when the replacement requests no height.
    package var headerHeight: CGFloat = 0 {
        didSet {
            if headerHeight != oldValue { needsLayout = true }
        }
    }

    /// Hosts the body and ordinary header once so changing slots does not disturb focus or scroll position.
    package init(content: NSView, defaultHeader: NSView, defaultHeaderHeight: CGFloat) {
        self.content = content
        self.defaultHeader = defaultHeader
        self.defaultHeaderHeight = defaultHeaderHeight
        super.init(frame: .zero)
        addSubview(content)
        addSubview(defaultHeader)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// The frame is composed in code with its host's body and header.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header starts at the visual top.
    override package var isFlipped: Bool { true }

    /// The live slots reflow as the split divider changes the card's size.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    /// Installs a replacement header and retains the default header to use when the slot closes.
    package func showHeader(_ replacement: NSView?) {
        guard header !== replacement else { return }
        header?.removeFromSuperview()
        header = replacement
        if let replacement { addSubview(replacement) }
        defaultHeader.isHidden = replacement != nil
        needsLayout = true
    }

    /// Installs the card's footer, leaving the body and its descendants mounted.
    package func showFooter(_ replacement: NSView?) {
        guard footer !== replacement else { return }
        footer?.removeFromSuperview()
        footer = replacement
        if let replacement { addSubview(replacement) }
        needsLayout = true
    }

    /// The body fills the remaining space while the footer anchors at the bottom edge.
    override package func layout() {
        super.layout()
        let shownHeader = header ?? defaultHeader
        let requested = header == nil || headerHeight <= 0 ? defaultHeaderHeight : headerHeight
        let top = min(requested, bounds.height)
        shownHeader.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top)
        let bottomHeight = min(footer?.fittingSize.height ?? 0, bounds.height - top)
        let bottom = bounds.height - bottomHeight
        footer?.frame = CGRect(x: 0, y: bottom, width: bounds.width, height: bottomHeight)
        content.frame = CGRect(x: 0, y: top, width: bounds.width, height: bottom - top)
    }
}

extension SideCardFrame {
    /// The shared title and close row at the head of a right card.
    package final class Header: NSView {
        /// The caption shown by the card and spoken for its group.
        package private(set) var title = ""
        /// Called when the native close control is pressed.
        package var onClose: () -> Void = {}
        /// The caller's native close control, with its current keyboard policy.
        package let close: NSButton
        /// The native heading.
        private let titleField = NSTextField(labelWithString: "")
        /// The caller's measured C30 and C35 roles.
        private let measure: Measure
        /// Colours resolved for the window's effective appearance.
        private let ink: () -> (title: NSColor, close: NSColor)

        /// The header's dimensions, resolved from the shell's shared design tokens.
        package struct Measure {
            /// Vertical pitch of the title and action.
            package let titleRow: CGFloat
            /// Space before the title.
            package let leading: CGFloat
            /// Space after the close target.
            package let trailing: CGFloat
            /// Side of the close target.
            package let closeSide: CGFloat
            /// Clearance between the title and close control.
            package let gap: CGFloat

            /// Supplies the same measured columns as the conversation header.
            package init(titleRow: CGFloat, leading: CGFloat, trailing: CGFloat, closeSide: CGFloat, gap: CGFloat) {
                self.titleRow = titleRow
                self.leading = leading
                self.trailing = trailing
                self.closeSide = closeSide
                self.gap = gap
            }
        }

        /// Mounts a native close action and a measured heading.
        package init(close: NSButton, font: NSFont, measure: Measure, ink: @escaping () -> (NSColor, NSColor)) {
            self.close = close
            self.measure = measure
            self.ink = ink
            super.init(frame: .zero)
            wantsLayer = true
            titleField.font = font
            titleField.lineBreakMode = .byTruncatingTail
            titleField.maximumNumberOfLines = 1
            let heading = NSAccessibility.Role(rawValue: "AXHeading")
            titleField.setAccessibilityRole(heading)
            titleField.cell?.setAccessibilityRole(heading)
            close.target = self
            close.action = #selector(closeClicked(_:))
            addSubview(titleField)
            addSubview(close)
            refreshColours()
        }

        /// Headers are assembled with a live native control.
        package required init?(coder: NSCoder) { nil }

        /// Top-down coordinates shared with the card.
        override package var isFlipped: Bool { true }

        /// Updates the title and the corresponding accessible name.
        package func show(title: String) {
            self.title = title
            titleField.stringValue = title
            setAccessibilityLabel(title)
            needsLayout = true
        }

        /// The title takes the available space up to the stable trailing target.
        override package func layout() {
            super.layout()
            let side = measure.closeSide
            let row = measure.titleRow
            close.frame = CGRect(x: bounds.width - measure.trailing - side, y: ((row - side) / 2).rounded(), width: side, height: side)
            titleField.sizeToFit()
            let width = min(titleField.frame.width, max(close.frame.minX - measure.gap - measure.leading, 0))
            titleField.frame = CGRect(x: measure.leading, y: ((row - titleField.frame.height) / 2).rounded(), width: width, height: titleField.frame.height)
        }

        /// Highlights follow the effective appearance of the native pane.
        override package func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshColours()
        }

        /// Resolves the heading and button roles in the mounted window's appearance.
        private func refreshColours() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let look = ink()
                titleField.textColor = look.title
                close.contentTintColor = look.close
            }
        }

        /// Forwards the action to the controller that owns the card.
        @objc private func closeClicked(_ sender: NSButton) {
            onClose()
        }
    }

    /// Places a floating surface between the supplied leading and trailing gutters.
    package static func cardBounds(in bounds: CGRect, leading: CGFloat, trailing: CGFloat, rightToLeft: Bool) -> CGRect {
        CGRect(x: rightToLeft ? trailing : leading, y: 0, width: max(bounds.width - leading - trailing, 0), height: bounds.height)
    }
}
