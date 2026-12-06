public import AppKit

/// The hit area over a sender's name or avatar, with an underline while their name is reached by the pointer.
open class SenderHitTargetView: NSView {
    /// Which part of the sender it covers.
    package enum Part: Sendable, Equatable {
        /// The picture: the hand, no underline.
        case picture
        /// The name: the hand and an underline under the name while hovered.
        case name(font: NSFont, colour: NSColor)
    }

    /// The part it covers.
    package var part: Part = .picture {
        didSet { needsDisplay = true }
    }
    /// Whether the name shows an underline.
    package private(set) var isHovered = false

    /// The host uses the same frame as the name or avatar it drew.
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    /// The target is built in code.
    public required init?(coder: NSCoder) { nil }

    /// The row's frames start at the top.
    public override var isFlipped: Bool { true }

    /// Updates the underline after the host resolves pointer reach.
    package func showUnderline(_ shown: Bool) {
        guard isHovered != shown else { return }
        isHovered = shown
        needsDisplay = true
    }

    /// How far under the baseline the underline's middle sits, as Slack's browser draws a hovered name or time.
    static let underlineDrop: CGFloat = 1.5

    /// The name's underline while hovered, under the name's baseline (the frame's top plus the font's ascender, as the
    /// row sets the name), a tenth of the font's size thick in whole device pixels, as a browser's automatic underline.
    public override func draw(_ dirtyRect: NSRect) {
        guard isHovered, case .name(let font, let colour) = part else {
            return
        }
        let scale = (unsafe window)?.backingScaleFactor ?? 2
        let thickness = max(HoverBarMetrics.stroke, (font.pointSize / 10 * scale).rounded(.down) / scale)
        let baseline = bounds.minY + font.ascender
        let line = CGRect(x: bounds.minX, y: baseline + Self.underlineDrop - thickness / 2, width: bounds.width, height: thickness)
        colour.setFill()
        backingAlignedRect(line, options: .alignAllEdgesNearest).fill()
    }
}
