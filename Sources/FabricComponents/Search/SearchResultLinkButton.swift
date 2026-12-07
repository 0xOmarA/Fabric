public import AppKit

/// A C64 result action with a measured one-line title and optional trailing disclosure.
open class SearchResultLinkButton: ActionButtonView {
    /// The action's measured height and optional disclosure geometry.
    package struct Metrics {
        /// The target's height.
        let height: CGFloat
        /// The gap between the displayed title and its disclosure.
        let disclosureGap: CGFloat
        /// The disclosure's reserved width.
        let disclosureWidth: CGFloat

        /// The current role's link and disclosure dimensions.
        package init(height: CGFloat, disclosureGap: CGFloat, disclosureWidth: CGFloat) {
            self.height = height
            self.disclosureGap = disclosureGap
            self.disclosureWidth = disclosureWidth
        }
    }

    /// The link's fitted geometry.
    private let metrics: Metrics
    /// Receives the title's supplied point size.
    private let titleFont: (CGFloat) -> NSFont
    /// Resolves the ink in the current appearance.
    private let ink: (NSAppearance) -> NSColor
    /// Resolves the disclosure in the computed ink.
    private let marker: (NSColor) -> NSImage?
    /// The words drawn by the action's face.
    package private(set) var shownWords = ""
    /// The title's actual font.
    private var faceFont: NSFont?
    /// Whether the action has a disclosure.
    private var showsDisclosure = false
    /// Whether the disclosure points up, as Slack's does while its menu is open.
    package var opened = false {
        didSet { if opened != oldValue { needsDisplay = true } }
    }
    /// An optional fixed accessibility name, such as the sort control's name.
    package var spokenName: String? {
        didSet { nameForAccessibility() }
    }

    /// The host supplies the link font, colours and optional marker.
    package init(
        metrics: Metrics, font: @escaping (CGFloat) -> NSFont, ink: @escaping (NSAppearance) -> NSColor,
        marker: @escaping (NSColor) -> NSImage?
    ) {
        self.metrics = metrics
        titleFont = font
        self.ink = ink
        self.marker = marker
        super.init(frame: .zero)
        isBordered = false
        title = ""
        reach = .shared
    }

    /// Result links are created with the role's metrics.
    public required init?(coder: NSCoder) { nil }

    /// Replaces the visible title without replacing the native action or its fixed spoken name.
    package func show(_ words: String, size: CGFloat, chevron: Bool) {
        shownWords = words
        faceFont = titleFont(size)
        showsDisclosure = chevron
        nameForAccessibility()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The sort name can stay fixed while the displayed option changes.
    private func nameForAccessibility() {
        let name = spokenName ?? (shownWords.isEmpty ? nil : shownWords)
        setAccessibilityLabel(name)
        cell?.setAccessibilityLabel(name)
    }

    /// The face's visible word width and reserved disclosure slot.
    override public var intrinsicContentSize: NSSize {
        /// The visible words' width in the face font.
        let text = faceFont.map { (shownWords as NSString).size(withAttributes: [.font: $0]).width } ?? 0
        /// The disclosure's gap and width, when it shows.
        let end = showsDisclosure ? metrics.disclosureGap + metrics.disclosureWidth : 0
        return CGSize(width: ceil(text + end), height: metrics.height)
    }

    /// The words' baseline from the action's top, as `draw` places them.
    package var baselineFromTop: CGFloat {
        guard let faceFont else { return 0 }
        let size = (shownWords as NSString).size(withAttributes: [.font: faceFont])
        return (intrinsicContentSize.height - size.height) / 2 + faceFont.ascender
    }

    /// Draws the same label and marker for the native actions.
    override public func draw(_ dirtyRect: NSRect) {
        guard let faceFont else {
            return
        }
        let colour = ink(effectiveAppearance)
        let attributes: [NSAttributedString.Key: Any] = [.font: faceFont, .foregroundColor: colour]
        let words = shownWords as NSString
        let size = words.size(withAttributes: attributes)
        words.draw(at: CGPoint(x: 0, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        if showsDisclosure, let image = marker(colour) {
            let box = CGRect(x: size.width + metrics.disclosureGap, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
            guard opened, let context = NSGraphicsContext.current?.cgContext else {
                image.draw(in: box)
                return
            }
            context.saveGState()
            context.translateBy(x: 0, y: box.midY * 2)
            context.scaleBy(x: 1, y: -1)
            image.draw(in: box)
            context.restoreGState()
        }
    }

    /// Re-resolves the title's role when the app changes appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The mouse points to the action only while it is enabled.
    override public func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    /// Top-left coordinates shared with the results page.
    override public var isFlipped: Bool { true }
}
