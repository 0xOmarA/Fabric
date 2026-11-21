package import AppKit

/// The state the field and the wash draw in, shared by one window's `FieldView` and `ListWashView`, so both redraw
/// once on each of 2.9.4's four triggers and always line up.
@MainActor
package final class FieldState {
    /// The theme drawn: the one the state was made with, else the theme views draw with now, so a change of the running
    /// theme (`RunningTheme`) reaches the field at its next draw.
    package var theme: FabricTheme {
        pinned ?? .current
    }
    /// The theme the state was made with, when one was given.
    private let pinned: FabricTheme?
    /// The reading direction.
    package var direction: FieldDirection {
        didSet { if direction != oldValue { changed() } }
    }
    /// The accessibility display options (Reduce Transparency and Increase Contrast reach the field).
    package private(set) var options: DisplayOptions
    /// The window's key state.
    package private(set) var keyState: WindowKeyState
    /// The views drawn from this state.
    private var views: [WeakFieldDrawer] = []
    /// The display-options registration, cancelled with the state.
    private var registration: DisplayOptionsRegistration?

    /// A state for one window: `options` is observed, so a change of the person's settings redraws once.
    package init(theme: FabricTheme? = nil, options: DisplayOptionsSource, keyState: WindowKeyState = .key, direction: FieldDirection = .leftToRight) {
        pinned = theme
        self.options = options.options
        self.keyState = keyState
        self.direction = direction
        registration = options.observe { [weak self] options in
            self?.update(options: options)
        }
    }

    /// Cancels the observation.
    isolated deinit {
        registration?.cancel()
    }

    /// Applies new display options; unchanged options redraw nothing.
    package func update(options: DisplayOptions) {
        guard options != self.options else {
            return
        }
        self.options = options
        changed()
    }

    /// Applies a key-state change (2.9.9); an unchanged state redraws nothing.
    package func update(keyState: WindowKeyState) {
        guard keyState != self.keyState else {
            return
        }
        self.keyState = keyState
        changed()
    }

    /// The painter's conditions in `appearance` (the views' effective appearance).
    package func conditions(in appearance: NSAppearance) -> FieldConditions {
        FieldConditions(
            appearance: DesignAppearance(appearance, contrast: options.contrast), transparency: options.transparency, keyState: keyState,
            direction: direction)
    }

    /// Registers a view that draws from this state.
    fileprivate func register(_ view: any FieldDrawer) {
        views.removeAll { $0.view == nil }
        views.append(WeakFieldDrawer(view: view))
    }

    /// Marks every registered view for one redraw.
    private func changed() {
        for entry in views {
            entry.view?.needsDisplay = true
        }
    }
}

/// A view that draws from a `FieldState`.
@MainActor
private protocol FieldDrawer: NSView {}

/// A weak reference to a registered view.
@MainActor
private struct WeakFieldDrawer {
    /// The view, while it lives.
    weak var view: (any FieldDrawer)?
}

/// The field (DESIGN.md C30, 2.9.4): the main window's root view, behind the split view, drawn by `FieldPainter`,
/// opaque and static. It holds the rail and the split view, is no accessibility element and never animates; it
/// redraws only when its size, its effective appearance, the display options or the key state change, and counts its
/// draws so `fieldIsStatic` can prove it.
///
/// ```swift
/// let field = FieldView(state: FieldState(options: .shared))
/// window.contentView = field
/// field.addSubview(rail); field.addSubview(splitView.view)
/// ```
package final class FieldView: NSView, FieldDrawer {
    /// The shared state.
    package let state: FieldState
    /// How many times the field has drawn (a work count, never a time).
    package private(set) var drawCount = 0
    /// The page over the field's content, told of every view added to the field.
    weak var cover: FieldCover?
    /// Direct children such as the search panel can stop covering controls without leaving the hierarchy.
    private var visibilityObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// The main window's dropped links (`LinkDrop`): a drag no view inside takes comes to the field, which hands it here;
    /// nil takes none.
    package var linkDrop: LinkDrop? {
        didSet {
            if linkDrop == nil {
                unregisterDraggedTypes()
            } else {
                registerForDraggedTypes(LinkDrop.draggedTypes)
            }
        }
    }

    /// A field drawing from `state`.
    package init(state: FieldState, frame: CGRect = .zero) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
        state.register(self)
    }

    /// Fields are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Rechecks individual control reach before the first laid-out frame of an overlay or its removal.
    override package func layout() {
        super.layout()
        refreshPointerReach()
    }

    /// Refreshes through the window's hit test after the set of visible children changes.
    private func refreshPointerReach() {
        if let window = FormKit.window(of: self) {
            PointerHover.refresh(in: window)
        }
    }

    /// The next layout will see the hierarchy after this view leaves.
    override package func willRemoveSubview(_ subview: NSView) {
        visibilityObservations.removeValue(forKey: ObjectIdentifier(subview))?.invalidate()
        super.willRemoveSubview(subview)
        needsLayout = true
    }

    // MARK: NSDraggingDestination

    /// A drag came over the field.
    override package func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        linkOperation(for: sender)
    }

    /// A drag moved over the field.
    override package func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        linkOperation(for: sender)
    }

    /// The drag left the field.
    override package func draggingExited(_ sender: (any NSDraggingInfo)?) {
        linkDrop?.end()
    }

    /// A drop is taken only when it carries a link the window can open now.
    override package func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !linkOperation(for: sender).isEmpty
    }

    /// The drop: its link opens, unless an in-window modal shows (it is what the person works in).
    override package func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard !showsModal, let linkDrop else {
            linkDrop?.end()
            return false
        }
        return linkDrop.drop(sender)
    }

    /// The operation for a drag of a link: none while an in-window modal shows over the field.
    private func linkOperation(for drag: any NSDraggingInfo) -> NSDragOperation {
        guard !showsModal, let linkDrop else {
            return []
        }
        return linkDrop.operation(for: drag)
    }

    /// Whether an in-window modal (Delete Message's dim layer, the media viewer) shows over the field.
    private var showsModal: Bool {
        subviews.contains { $0 is ModalScrimView || $0 is MediaViewerView }
    }

    /// What assistive applications reach in the field: only the dim layer of an in-window modal while one shows over it
    /// (Delete Message, `ModalScrimView`) or the media viewer (`MediaViewerView`, DESIGN.md C71), so VoiceOver stays
    /// inside it as the mouse and the keyboard do; otherwise the field's content.
    override package func accessibilityChildren() -> [Any]? {
        if let scrim = subviews.last(where: { $0 is ModalScrimView || $0 is MediaViewerView }) {
            return [scrim]
        }
        return super.accessibilityChildren()
    }

    /// The field's coordinates run from the top leading corner, as 2.6.2 states its centres.
    override package var isFlipped: Bool {
        true
    }

    /// Opaque: nothing shows through the field.
    override package var isOpaque: Bool {
        true
    }

    /// The field never animates, so no layer action runs on it.
    override package func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return layer
    }

    /// A size change is one of the four triggers.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// An appearance change is one of the four triggers.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// A view placed above or below another while a page covers the field waits under the page in that place among the
    /// covered views (`FieldCover`), so it is in its place when the page goes.
    override package func addSubview(_ view: NSView, positioned place: NSWindow.OrderingMode, relativeTo otherView: NSView?) {
        if let cover, cover.place(view, place, relativeTo: otherView) {
            return
        }
        super.addSubview(view, positioned: place, relativeTo: otherView)
    }

    /// A view added while a page covers the field waits under the page (`FieldCover`).
    override package func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        cover?.added(subview)
        visibilityObservations[ObjectIdentifier(subview)] = subview.observe(\.isHidden, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.refreshPointerReach()
            }
        }
        needsLayout = true
    }

    /// The painter for the current bounds and conditions.
    package var painter: FieldPainter {
        FieldPainter(theme: state.theme, size: bounds.size, conditions: state.conditions(in: effectiveAppearance))
    }

    /// Draws the field.
    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        drawCount &+= 1
        painter.draw(in: context, rect: dirtyRect)
    }
}

/// The list pane's frost (DESIGN.md 2.9.5): the field mixed toward `listWash` at the same window point, drawn, not
/// sampled. It fills the sidebar item's whole area: the frost inside the rounded pane and the unmixed field outside its
/// corners, so no pixel of the system material shows. Rows draw on it exactly; nothing in it is vibrant.
package final class ListWashView: NSView, FieldDrawer {
    /// The shared state.
    package let state: FieldState
    /// The window's field, whose coordinates the wash evaluates in.
    package weak var field: FieldView?
    /// How many times the wash has drawn.
    package private(set) var drawCount = 0
    /// The pane's corners, as the leading pane takes them (2.4): the two leading corners in Slack's container, the top
    /// leading corner only edge to edge.
    package var corners: PaneCorners = .floating {
        didSet { if corners != oldValue { needsDisplay = true } }
    }

    /// A wash drawing from `state` over `field`.
    package init(state: FieldState, field: FieldView, frame: CGRect = .zero) {
        self.state = state
        self.field = field
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        state.register(self)
    }

    /// Washes are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as the field's.
    override package var isFlipped: Bool {
        true
    }

    /// Nothing in the list pane is vibrant: the wash is opaque and offscreen renders have no vibrancy (2.9.5).
    override package var allowsVibrancy: Bool {
        false
    }

    /// No layer action runs on the wash.
    override package func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return layer
    }

    /// A size change redraws the wash.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// A move redraws the wash too: the field under it is another part of the window.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        let changed = newOrigin != frame.origin
        super.setFrameOrigin(newOrigin)
        if changed {
            needsDisplay = true
        }
    }

    /// An appearance change redraws the wash.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The rounded corners and the rim change sides with the direction.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsDisplay = true }
    }

    /// The pane's rectangle in the field's window coordinates.
    package var paneRectInField: CGRect {
        guard let field else {
            return bounds
        }
        return convert(bounds, to: field)
    }

    /// The field's painter, or one for the wash's own size when no field is attached.
    private var painter: FieldPainter {
        field?.painter ?? FieldPainter(theme: state.theme, size: bounds.size, conditions: state.conditions(in: effectiveAppearance))
    }

    /// Draws the field at this place of the window, then the wash inside the rounded pane.
    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        drawCount &+= 1
        let pane = paneRectInField
        context.saveGState()
        context.translateBy(x: -pane.minX, y: -pane.minY)
        let painter = painter
        painter.draw(in: context, rect: pane)
        painter.drawWash(in: context, paneRect: pane, clip: corners.path(in: pane, leftToRight: userInterfaceLayoutDirection == .leftToRight))
        drawRim(in: context, pane: pane)
        context.restoreGState()
    }

    /// In dark, inside Slack's container, its rim along the pane's leading, top and bottom edges in `cardRim`: the
    /// conversation card's own rim draws the edge they share. Light, edge to edge and Increase Contrast draw none. The
    /// leading edge is the right one in a right-to-left language.
    private func drawRim(in context: CGContext, pane: CGRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: state.options.contrast)
        guard corners == .floating, appearance.isDark, !appearance.isHighContrast, FabricColor.draws(.cardRim, in: appearance),
            let width = ColourRole.cardRim.strokeWidth(in: appearance)
        else {
            return
        }
        let radius = FabricMetric[.cardRadius]
        let inset = pane.insetBy(dx: width / 2, dy: width / 2)
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        let (open, leading) = leftToRight ? (pane.maxX, inset.minX) : (pane.minX, inset.maxX)
        let rim = CGMutablePath()
        rim.move(to: CGPoint(x: open, y: inset.minY))
        rim.addArc(tangent1End: CGPoint(x: leading, y: inset.minY), tangent2End: CGPoint(x: leading, y: inset.maxY), radius: max(radius - width / 2, 0))
        rim.addArc(tangent1End: CGPoint(x: leading, y: inset.maxY), tangent2End: CGPoint(x: open, y: inset.maxY), radius: max(radius - width / 2, 0))
        rim.addLine(to: CGPoint(x: open, y: inset.maxY))
        context.addPath(rim)
        context.setStrokeColor(FabricColor.resolved(.cardRim, in: appearance).color.cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }
}

/// The list pane's corner shape (2.4, 2.9.12).
nonisolated package enum PaneCorners: Sendable, Hashable, CaseIterable {
    /// Slack's container: `cardRadius` at the two leading corners; the trailing side meets the conversation card.
    case floating
    /// Edge to edge: `cardRadius` at the top leading corner, every other corner square.
    case edgeToEdge

    /// The pane's outline in `rect` (top-left coordinates), its leading corners on the left, or on the right when not
    /// `leftToRight`.
    package func path(in rect: CGRect, leftToRight: Bool = true) -> CGPath {
        let radius = FabricMetric[.cardRadius]
        switch self {
        case .floating:
            return FloatingCardView.path(
                in: rect, radii: CornerRadii(topLeading: radius, topTrailing: 0, bottomLeading: radius, bottomTrailing: 0), flipped: true, leftToRight: leftToRight)
        case .edgeToEdge:
            return FloatingCardView.path(
                in: rect, radii: CornerRadii(topLeading: radius, topTrailing: 0, bottomLeading: 0, bottomTrailing: 0), flipped: true, leftToRight: leftToRight)
        }
    }
}
