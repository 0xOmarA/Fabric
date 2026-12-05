package import AppKit

/// The material the search suggestion surface draws in its current appearance.
package struct SearchSuggestionsMaterial {
    /// The opaque sheet behind the live editor and its suggestions.
    package let fill: NSColor
    /// The outside edge and the rule beneath the editor.
    package let edge: NSColor
    /// The soft shadow cast over the conversation.
    package let shadow: NSColor
    /// The rule under the editor.
    package let rule: NSColor

    /// Resolves the sheet's roles for the current appearance.
    package init(fill: NSColor, edge: NSColor, shadow: NSColor, rule: NSColor? = nil) {
        self.fill = fill
        self.edge = edge
        self.shadow = shadow
        self.rule = rule ?? edge
    }
}

/// A single opaque sheet around the live editor, scrollable suggestions and pinned key hints (DESIGN C63).
package final class SearchSuggestionsSurface: NSView {
    /// The reserved row for the native editor.
    package static let queryHeight: CGFloat = 48.5
    /// The fixed keyboard hints beneath the scroller.
    package static let footerHeight: CGFloat = 45
    /// The longest regular catalogue or history region.
    package static let browsingHeight: CGFloat = 480
    /// The compact first screen of matched suggestions while typing, with further rows scrollable.
    package static let typingHeight: CGFloat = 320
    /// The radius of the card and its shadow outline.
    private static let radius: CGFloat = 8
    /// The outline and editor-divider thickness.
    private static let line: CGFloat = 1
    /// The opacity of the card's shadow.
    private static let shadowOpacity: Float = 1
    /// The shadow's blur.
    private static let shadowBlur: CGFloat = 6
    /// The feather and lift of the cast shadow.
    private static let shadowOffset = CGSize(width: 0, height: -4)
    /// The body scrolls independently of the native editor and footer.
    package let scroller = NSScrollView()
    /// The rounded plate clips the scroll view and footer at the outer corners.
    private let plate = Plate()
    /// The rule immediately after the editor.
    private let queryRule = NSView()
    /// The footer supplied by the composed panel.
    private let footer: NSView
    /// Resolves the sheet's colours in the view's drawing appearance.
    private let material: () -> SearchSuggestionsMaterial
    /// The editor remains mounted in the toolbar while the sheet provides its backing.
    package var hasQuery = false {
        didSet {
            guard hasQuery != oldValue else { return }
            queryRule.isHidden = !hasQuery
            needsLayout = true
        }
    }
    /// The panel shows keyboard hints only when its content provides them.
    package var hasFooter = false {
        didSet {
            guard hasFooter != oldValue else { return }
            footer.isHidden = !hasFooter
            needsLayout = true
        }
    }

    /// Attaches the suggestion document and hint footer once and leaves them mounted as their contents change.
    package init(document: NSView, footer: NSView, material: @escaping () -> SearchSuggestionsMaterial) {
        self.footer = footer
        self.material = material
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOpacity = Self.shadowOpacity
        layer?.shadowRadius = Self.shadowBlur
        layer?.shadowOffset = Self.shadowOffset
        plate.wantsLayer = true
        plate.layer?.cornerRadius = Self.radius
        plate.layer?.cornerCurve = .continuous
        plate.layer?.borderWidth = Self.line
        plate.layer?.masksToBounds = true
        addSubview(plate)
        scroller.drawsBackground = false
        scroller.contentView.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = document
        plate.addSubview(scroller)
        plate.addSubview(footer)
        footer.isHidden = true
        queryRule.wantsLayer = true
        queryRule.isHidden = true
        plate.addSubview(queryRule)
        updateMaterial()
    }

    /// The surface is composed with a document and footer in code.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The query, suggestions and footer are placed from the top down.
    override package var isFlipped: Bool { true }

    /// Reflows the document and keeps the shadow path aligned when the window resizes.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    /// The fitted height about the editor, with only the body capped for scrolling.
    package func fittedHeight(rowsHeight: CGFloat, typing: Bool) -> CGFloat {
        queryBottom + min(rowsHeight, typing ? Self.typingHeight : Self.browsingHeight) + hintsHeight
    }

    /// The editor and its divider occupy the first row only while the live field is present.
    private var queryBottom: CGFloat { hasQuery ? Self.queryHeight + Self.line : 0 }
    /// The footer takes no height when hidden.
    private var hintsHeight: CGFloat { hasFooter ? Self.footerHeight : 0 }

    /// Keeps the query rule and footer fixed while the middle scrolls.
    override package func layout() {
        super.layout()
        plate.frame = bounds
        queryRule.frame = CGRect(x: 0, y: Self.queryHeight, width: bounds.width, height: Self.line)
        scroller.frame = CGRect(x: 0, y: queryBottom, width: bounds.width, height: max(bounds.height - queryBottom - hintsHeight, 0))
        footer.frame = CGRect(x: 0, y: bounds.height - hintsHeight, width: bounds.width, height: hintsHeight)
        layer?.shadowPath = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).cgPath
    }

    /// Resolves the opaque material in the new window appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }

    /// Applies the current opacity and border roles to the three parts of the single surface.
    private func updateMaterial() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = material()
            plate.layer?.backgroundColor = colors.fill.cgColor
            plate.layer?.borderColor = colors.edge.cgColor
            queryRule.layer?.backgroundColor = colors.rule.cgColor
            layer?.shadowColor = colors.shadow.cgColor
        }
    }

    /// The surface's clipping plate uses the outer component's top-down geometry.
    private final class Plate: NSView {
        /// The query sits at the visual top.
        override var isFlipped: Bool { true }
    }
}
