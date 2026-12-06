internal import AppKit
internal import FabricComponents
internal import FabricStrings

/// Slack's buttons over a hovered picture's top trailing corner: download and More, each on a dark rimmed plate.
final class MediaHoverButtons: NSView {
    /// Slack's sizes and placement over the picture.
    enum Metrics {
        /// Each button's side.
        static let side: CGFloat = 28
        /// The space between the two.
        static let gap: CGFloat = 2
        /// Their distance from the picture's top and trailing edges.
        static let inset: CGFloat = 8
        /// Each plate's corners.
        static let radius: CGFloat = 4
        /// The glyph's side.
        static let glyph: CGFloat = 18
        /// The pair's width.
        static var width: CGFloat { 2 * side + gap }
    }

    /// Saves the file.
    let download = IconButton(
        image: SlackComposerGlyph.viewerDownload.image(side: Metrics.glyph), tint: .mediaActionGlyph, label: L10n.mediaHoverDownload(), shape: .composer)
    /// Opens the message's More actions menu.
    let more = IconButton(
        image: SlackComposerGlyph.ellipsisVertical.image(side: Metrics.glyph), tint: .mediaActionGlyph, label: L10n.tooltipMoreActions(), shape: .composer)
    /// The plates under the two buttons.
    private let plates = [
        FormSurfaceView(fill: .mediaActionFill, edge: .mediaActionEdge, radius: Metrics.radius),
        FormSurfaceView(fill: .mediaActionFill, edge: .mediaActionEdge, radius: Metrics.radius),
    ]
    /// Runs on Download.
    var onDownload: () -> Void = {}
    /// Runs on More, with the button the menu opens from.
    var onMore: (NSView) -> Void = { _ in }

    /// The pair, hidden until the pointer comes over the picture.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Metrics.width, height: Metrics.side))
        for (plate, button) in zip(plates, [download, more]) {
            // VoiceOver reaches both through the message's own actions (Save to File, the message menu).
            button.hideFromVoiceOver(because: .rowAction)
            addSubview(plate)
            addSubview(button)
            button.hoverFill = .mediaActionHover
            button.target = self
            button.action = #selector(pressed(_:))
        }
        isHidden = true
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The row's frames start at the top.
    override var isFlipped: Bool { true }

    /// Places download first and More after it, in reading order.
    override func layout() {
        super.layout()
        let leftToRight = userInterfaceLayoutDirection != .rightToLeft
        for (index, (plate, button)) in zip(plates, [download, more]).enumerated() {
            let slot = leftToRight ? index : 1 - index
            let frame = CGRect(x: CGFloat(slot) * (Metrics.side + Metrics.gap), y: 0, width: Metrics.side, height: Metrics.side)
            plate.frame = frame
            button.frame = frame
        }
    }

    /// Where the pair goes over a picture at `media` (the row's coordinates): its top trailing corner, inset.
    static func frame(over media: CGRect, leftToRight: Bool) -> CGRect {
        let x = leftToRight ? media.maxX - Metrics.inset - Metrics.width : media.minX + Metrics.inset
        return CGRect(x: x, y: media.minY + Metrics.inset, width: Metrics.width, height: Metrics.side)
    }

    /// A button was pressed.
    @objc private func pressed(_ sender: NSView) {
        if sender === download {
            onDownload()
        } else {
            onMore(sender)
        }
    }
}
