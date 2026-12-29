public import AppKit

/// Measured placement of the history controls, search field and Help in the window's toolbar (DESIGN 3.3.2).
nonisolated package struct ToolbarBandMetrics: Sendable {
    /// The height and square hit size of the native controls.
    package let controlHeight: CGFloat
    /// The earliest leading edge of Back, clear of the window controls.
    package let arrowsFloor: CGFloat
    /// Help's centre measured from the window's trailing edge.
    package let helpTrailing: CGFloat
    /// The centre of Forward measured back from the search field's leading edge.
    package let forwardBeforeSearch: CGFloat
    /// The distance from the centre of Back to the centre of Forward.
    package let arrowPitch: CGFloat
    /// The lower and upper measured search-field widths.
    package let searchWidths: ClosedRange<CGFloat>
    /// The gap between the expanded search field and Help.
    package let searchBeforeHelp: CGFloat
    /// The initial conversation leading edge before the window reports its layout.
    package let defaultLeading: CGFloat
    /// The centre of History measured back from the search field's leading edge, with Forward and Back an arrow pitch
    /// apart before it; nil for a band without History.
    package let historyBeforeSearch: CGFloat?
    /// History's own side, centred in its slot; nil fills the slot.
    package let historySide: CGFloat?
    /// The band's provisional width before the native toolbar measures it.
    static let provisionalWidth: CGFloat = 800
    /// A band glyph's opacity while pressed.
    package static let pressedGlyphOpacity: CGFloat = 0.7
    /// A band button's opacity while there is nowhere to go.
    package static let disabledOpacity: CGFloat = 0.42

    /// Uses the design table's values for both the view and its host's coordinate queries.
    package init(
        controlHeight: CGFloat, arrowsFloor: CGFloat, helpTrailing: CGFloat, forwardBeforeSearch: CGFloat, arrowPitch: CGFloat,
        searchWidths: ClosedRange<CGFloat>, searchBeforeHelp: CGFloat, defaultLeading: CGFloat, historyBeforeSearch: CGFloat? = nil,
        historySide: CGFloat? = nil
    ) {
        self.historyBeforeSearch = historyBeforeSearch
        self.historySide = historySide
        self.controlHeight = controlHeight
        self.arrowsFloor = arrowsFloor
        self.helpTrailing = helpTrailing
        self.forwardBeforeSearch = forwardBeforeSearch
        self.arrowPitch = arrowPitch
        self.searchWidths = searchWidths
        self.searchBeforeHelp = searchBeforeHelp
        self.defaultLeading = defaultLeading
    }

    /// The conversation leading edge, or the first position that also clears the title bar's window controls.
    package func searchLeading(contentLeading: CGFloat) -> CGFloat {
        let arrows = historyBeforeSearch.map { $0 + 2 * arrowPitch } ?? forwardBeforeSearch + arrowPitch
        return max(contentLeading, arrowsFloor + arrows + controlHeight / 2)
    }

    /// Forward's centre before the search field's leading edge: an arrow pitch before History where the band has it.
    package var forwardCentreBeforeSearch: CGFloat {
        historyBeforeSearch.map { $0 + arrowPitch } ?? forwardBeforeSearch
    }

    /// The search field takes two thirds of the width beyond its leading edge and Slack's trailing group, within the limits.
    package func searchWidth(leading: CGFloat, windowWidth: CGFloat) -> CGFloat {
        min(max((windowWidth - leading - 77.5) * 2 / 3, searchWidths.lowerBound), searchWidths.upperBound).rounded()
    }
}

/// The mounted toolbar band. The host supplies its native controls, measured tokens, actions and history images.
open class ToolbarBand: FlippedProgrammaticView {
    /// The mounted history controls keep their native actions and focus state during layout.
    private let history: (back: NSButton, forward: NSButton)
    /// The existing search field remains mounted when the suggestions panel opens.
    private let searchControl: NSSearchField
    /// The existing Help control.
    private let helpControl: NSButton
    /// Slack's History button after Forward, when the host has one.
    private let historyControl: NSButton?
    /// The same measured layout in each writing direction.
    private let metrics: ToolbarBandMetrics
    /// Supplies the existing forward and back symbols, pointed in the current reading direction.
    private let arrowImages: @MainActor (NSUserInterfaceLayoutDirection) -> (back: NSImage?, forward: NSImage?)
    /// The last direction applied to the history controls.
    private var arrowsDirection: NSUserInterfaceLayoutDirection?

    /// The band's own controls around the search field: back, forward and Help.
    package var titleControls: [NSView] { [history.back, history.forward] + [historyControl].compactMap { $0 } + [helpControl] }

    /// The span along the band, in its own coordinates, between the controls before the search field and the controls
    /// after it: the search field's suggestions panel stays inside it, so it never meets back, forward or Help (the
    /// owner's report of 2026-11-23, "the search bar at the top always sits above everything").
    package var clearSpan: ClosedRange<CGFloat> {
        let field = restingSearchFrame ?? searchControl.frame
        let before = titleControls.map(\.frame).filter { $0.maxX <= field.midX }.map(\.maxX).max() ?? bounds.minX
        let after = titleControls.map(\.frame).filter { $0.minX >= field.midX }.map(\.minX).min() ?? bounds.maxX
        return before...max(before, after)
    }

    /// The conversation's leading edge, expressed in window coordinates in its layout direction.
    package var contentLeading: CGFloat {
        didSet { if contentLeading != oldValue { needsLayout = true } }
    }
    /// The full width the host reports, or zero until the toolbar is laid out for the first time.
    package var windowWidth: CGFloat = 0 {
        didSet { if windowWidth != oldValue { needsLayout = true } }
    }
    /// The field's normal frame in this band, even while the query editor is expanded.
    package private(set) var restingSearchFrame: CGRect?
    /// The panel's first row, measured from the window's leading edge and the field's normal height.
    package var expandedSearchPlace: (leading: CGFloat, width: CGFloat, drop: CGFloat)? {
        didSet {
            if expandedSearchPlace?.leading != oldValue?.leading || expandedSearchPlace?.width != oldValue?.width
                || expandedSearchPlace?.drop != oldValue?.drop {
                needsLayout = true
            }
        }
    }
    /// Lets the host attach its window-specific search routing when AppKit mounts the toolbar item.
    package var onMove: () -> Void = {}

    /// Mounts the native controls in their reading and accessibility order.
    package init(
        back: NSButton, forward: NSButton, historyMenu: NSButton? = nil, search: NSSearchField, help: NSButton, metrics: ToolbarBandMetrics,
        arrowImages: @escaping @MainActor (NSUserInterfaceLayoutDirection) -> (back: NSImage?, forward: NSImage?)
    ) {
        history = (back, forward)
        historyControl = historyMenu
        searchControl = search
        helpControl = help
        self.metrics = metrics
        self.arrowImages = arrowImages
        contentLeading = metrics.defaultLeading
        super.init(frame: CGRect(x: 0, y: 0, width: ToolbarBandMetrics.provisionalWidth, height: metrics.controlHeight))
        setAccessibilityElement(false)
        for view in [back, forward, historyMenu, search, help].compactMap({ $0 }) as [NSView] { addSubview(view) }
        pointArrows()
    }

    /// The native toolbar chooses the width, and the measured controls define the band's height.
    override public var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: metrics.controlHeight) }

    /// The band moved into a window.
    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMove()
    }

    /// The band moved into the toolbar's item viewer.
    override public func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        onMove()
    }

    /// Mirrors the existing native search field with the rest of the band.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            searchControl.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// The space between controls retains the window's native title-bar drag behavior.
    override public var mouseDownCanMoveWindow: Bool { true }

    private weak var confirmation: NSView?

    /// Use the space between Search and Help, without moving either control.
    package func placeConfirmation(_ notice: NSView) -> Bool {
        guard !isHiddenOrHasHiddenAncestor else { return false }
        let gap = userInterfaceLayoutDirection == .rightToLeft
            ? (helpControl.frame.maxX, searchControl.frame.minX) : (searchControl.frame.maxX, helpControl.frame.minX)
        guard notice.frame.width + 16 <= gap.1 - gap.0, notice.frame.height <= bounds.height else { return false }
        let x = ((gap.0 + gap.1 - notice.frame.width) / 2).rounded()
        notice.frame.origin = CGPoint(x: x, y: (bounds.midY - notice.frame.height / 2).rounded())
        if !notice.isDescendant(of: self) { addSubview(notice) }
        confirmation = notice
        return true
    }

    /// Positions the live controls inside the toolbar, keeping the window controls and Help clear.
    override public func layout() {
        super.layout()
        pointArrows()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let left = convert(CGPoint.zero, to: nil).x
        let windowWidth = windowWidth > 0 ? windowWidth : left + bounds.width
        let origin = rtl ? windowWidth - (left + bounds.width) : left
        let height = metrics.controlHeight
        let top = ((bounds.height - height) / 2).rounded()
        /// Converts a leading coordinate in the full window into this toolbar item.
        func local(_ windowX: CGFloat) -> CGFloat { (windowX - origin).rounded() }
        /// The same hit rectangle in either writing direction.
        func position(at leading: CGFloat, width: CGFloat) -> CGRect {
            let x = rtl ? bounds.width - leading - width : leading
            return CGRect(x: x.rounded(), y: top, width: max(width, 0), height: height)
        }
        let helpLeading = min(local(windowWidth - metrics.helpTrailing - height / 2), bounds.width - height)
        helpControl.frame = position(at: helpLeading, width: height)
        let leading = metrics.searchLeading(contentLeading: contentLeading)
        let end = helpLeading - metrics.searchBeforeHelp
        let floor = local(metrics.searchLeading(contentLeading: 0))
        var start = local(leading)
        let wanted = metrics.searchWidth(leading: leading, windowWidth: windowWidth)
        var width = min(wanted, end - start)
        let least = max(min(metrics.searchWidths.lowerBound, end - floor), 0)
        if width < least {
            start = max(floor, end - least)
            width = end - start
        }
        let forwardCentre = start - metrics.forwardCentreBeforeSearch
        if let historyControl {
            historyControl.frame = position(at: forwardCentre + metrics.arrowPitch - height / 2, width: height)
            if let side = metrics.historySide {
                let inset = (height - side) / 2
                historyControl.frame = historyControl.frame.insetBy(dx: inset, dy: inset)
            }
        }
        history.forward.frame = position(at: forwardCentre - height / 2, width: height)
        history.back.frame = position(at: forwardCentre - metrics.arrowPitch - height / 2, width: height)
        let resting = position(at: start, width: width)
        restingSearchFrame = resting
        if let expanded = expandedSearchPlace {
            let leading = local(expanded.leading)
            let field = position(at: leading, width: min(expanded.width, end - leading))
            searchControl.frame = field.offsetBy(dx: 0, dy: isFlipped ? expanded.drop : -expanded.drop)
        } else {
            searchControl.frame = resting
        }
        if let confirmation, confirmation.isDescendant(of: self), !placeConfirmation(confirmation) {
            confirmation.removeFromSuperview()
        }
    }

    /// Points Back toward the leading edge and Forward toward the trailing edge.
    private func pointArrows() {
        let direction = userInterfaceLayoutDirection
        guard direction != arrowsDirection else { return }
        arrowsDirection = direction
        let images = arrowImages(direction)
        history.back.image = images.back
        history.forward.image = images.forward
        history.back.needsDisplay = true
        history.forward.needsDisplay = true
    }
}
