public import AppKit

/// The C69 inline sentence and optional action, with a leading mark when the state needs one.
open class InlineNoticeLine: NSView {
    /// The sentence in the surface's secondary text role.
    package let sentence: NSTextField
    /// The single native action, where the state offers one.
    package let actionControl: NSButton?
    /// The weather mark when one is appropriate.
    private let marker: (view: NSView, size: CGSize)?
    /// AppKit adds this inset inside the sentence's frame.
    private static let textInset: CGFloat = 2
    /// The mark's ink to the first letter.
    private static let markerGap: CGFloat = 3.5
    /// The horizontal or stacked distance to the native control.
    private static let actionGap: CGFloat = 8
    /// The gap below a wrapped sentence to the control.
    private static let stackedGap: CGFloat = 6
    /// A minimum readable width for the wrapped sentence.
    private static let minimumWidth: CGFloat = 40
    /// The control's own text baseline.
    private let actionBaseline: () -> CGFloat

    /// Installs the native sentence, optional remedy and decorative artwork.
    package init(sentence: NSTextField, action: NSButton?, marker: (NSView, CGSize)? = nil, actionBaseline: @escaping () -> CGFloat) {
        self.sentence = sentence
        actionControl = action
        self.marker = marker
        self.actionBaseline = actionBaseline
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 22))
        if let marker { addSubview(marker.0) }
        addSubview(sentence)
        if let action { addSubview(action) }
    }

    /// Inline states are built with native controls.
    public required init?(coder: NSCoder) { nil }

    /// Places content from the top edge of its host.
    override public var isFlipped: Bool { true }

    /// Whether the action fits next to the sentence at this width.
    package private(set) var actionBesideSentence = true

    /// Lays out both the wide placement and the wrapped action placement.
    override public func layout() {
        super.layout()
        let textX = marker.map { $0.size.width + Self.markerGap - Self.textInset } ?? 0
        let natural = sentence.attributedStringValue.size().width.rounded(.up) + 2 * Self.textInset
        let actionWidth = actionControl.map { $0.frame.width + Self.actionGap } ?? 0
        let available = bounds.width - textX
        actionBesideSentence = actionControl == nil || natural + actionWidth <= available
        let textWidth = max(actionBesideSentence ? min(natural, available - actionWidth) : available, Self.minimumWidth)
        let size = sentence.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        sentence.frame = CGRect(x: textX, y: 0, width: textWidth, height: size.height.rounded(.up))
        if let actionControl {
            if actionBesideSentence {
                let sentenceBaseline = sentence.firstBaselineOffsetFromTop
                let controlBaseline = actionBaseline()
                let baseline = max(sentenceBaseline, controlBaseline)
                sentence.frame.origin.y = baseline - sentenceBaseline
                actionControl.frame.origin = CGPoint(x: sentence.frame.maxX + Self.actionGap, y: baseline - controlBaseline)
            } else {
                actionControl.frame.origin = CGPoint(x: textX, y: sentence.frame.maxY + Self.stackedGap)
            }
        }
        if let marker {
            let baseline = sentence.frame.minY + sentence.firstBaselineOffsetFromTop
            marker.view.frame = CGRect(x: 0, y: (baseline - marker.size.height).rounded(), width: marker.size.width, height: marker.size.height)
        }
    }

    /// The fitted height of its sentence and action.
    package var contentHeight: CGFloat { max(sentence.frame.maxY, actionControl?.frame.maxY ?? 0) }
}
