package import AppKit
internal import SwiftUI

/// The key itself, drawn by the same passive component in setup and Settings.
package final class RecoveryKeyCardView: NSView {
    /// The labelled key text.
    package let label: SetupFormLabel
    /// The line and card colour roles resolved by its host.
    private var palette: (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor)
    /// The visible outline stays inside the card without clipping the border at its corners.
    private let outline = CAShapeLayer()

    /// Displays the account's already formatted recovery key with no editing or copy behaviour.
    package init(key: String, description: String, palette: @escaping (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor)) {
        self.palette = palette
        label = SetupFormLabel(text: NSAttributedString(string: RecoveryKeyCardMetrics.display(key)))
        super.init(frame: .zero)
        label.setAccessibilityLabel(description)
        label.cell?.setAccessibilityLabel(description)
        wantsLayer = true
        layer?.cornerRadius = RecoveryKeyCardMetrics.radius
        layer?.cornerCurve = .continuous
        outline.fillColor = nil
        layer?.addSublayer(outline)
        addSubview(label)
        paint()
    }

    /// Key cards must be created with the key to display.
    package required init?(coder: NSCoder) { nil }

    /// The card's text is centred in both coordinates with 16 pt around the prepared lines.
    override package func layout() {
        super.layout()
        let inset = RecoveryKeyCardMetrics.inset
        let textWidth = max(0, bounds.width - 2 * inset)
        label.frame = CGRect(x: inset, y: inset, width: textWidth, height: max(0, bounds.height - 2 * inset))
        let half = RecoveryKeyCardMetrics.edge / 2
        let edgeFrame = bounds.insetBy(dx: half, dy: half)
        outline.frame = bounds
        outline.path = RoundedRectangle(cornerRadius: RecoveryKeyCardMetrics.radius - half, style: .continuous).path(in: edgeFrame).cgPath
        outline.lineWidth = RecoveryKeyCardMetrics.edge
    }

    /// Composes the card and the host's native actions, keeping the actions independent of the displayed key.
    package func row(copy: NSButton, save: NSButton, width: CGFloat, gap: CGFloat, leadingAligned: Bool) -> SetupRow {
        let cardHeight = fittedHeight(forWidth: width)
        let copySize = copy.frame.size
        let saveSize = save.frame.size
        let height = cardHeight + RecoveryKeyCardMetrics.actionClearance + max(copySize.height, saveSize.height)
        return SetupRow(kind: .recoveryKey, height: height, views: [self, copy, save]) { frame in
            self.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: cardHeight)
            let x = leadingAligned ? frame.minX : (frame.midX - (copySize.width + gap + saveSize.width) / 2).rounded()
            let y = self.frame.maxY + RecoveryKeyCardMetrics.actionClearance
            copy.frame = CGRect(origin: CGPoint(x: x, y: y), size: copySize)
            save.frame = CGRect(origin: CGPoint(x: x + copySize.width + gap, y: y), size: saveSize)
        }
    }

    /// Replaces the displayed key and role colours when the hosting form changes.
    package func show(key: String, palette: @escaping (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor)) {
        self.palette = palette
        label.stringValue = RecoveryKeyCardMetrics.display(key)
        paint()
    }

    /// The natural width for the settings host's unspecified proposal.
    package var preferredWidth: CGFloat {
        label.unwrappedWidth + 2 * RecoveryKeyCardMetrics.inset
    }

    /// Uses one fitting policy in AppKit and SwiftUI.
    package func fittedHeight(forWidth width: CGFloat) -> CGFloat {
        let inset = RecoveryKeyCardMetrics.inset
        return label.height(forColumnWidth: max(0, width - 2 * inset)) + 2 * inset
    }

    /// Reapplies the sign-in or Settings palette when the appearance changes.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Updates the fill, border and already displayed key as a unit.
    private func paint() {
        let look = palette(effectiveAppearance)
        layer?.backgroundColor = look.fill.cgColor
        outline.strokeColor = look.edge.cgColor
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        label.attributedStringValue = NSAttributedString(
            string: label.stringValue,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: RecoveryKeyCardMetrics.typeSize, weight: .medium), .foregroundColor: look.ink, .paragraphStyle: style])
    }
}
