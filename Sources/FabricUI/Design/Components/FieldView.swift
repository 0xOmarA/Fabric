package import AppKit
package import FabricComponents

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
package final class FieldView: WindowFieldSurface, FieldDrawer {
    /// The shared state.
    package let state: FieldState
    private let backdrop = CALayer()
    private let conic = CALayer()
    private let linear = CAGradientLayer()
    private var lifts: [CALayer] = []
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
        super.init(frame: frame, opaque: true)
        artwork = { [weak self] in
            self.map { WindowFieldArtwork(background: $0.painter.draw(in:rect:)) }
        }
        state.register(self)
    }

    /// Fields are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    override package var wantsUpdateLayer: Bool { true }

    override package func draw(_ dirtyRect: CGRect) {
        if FormKit.window(of: self)?.isVisible == true {
            updateLayer()
        } else {
            super.draw(dirtyRect)
        }
    }

    /// Updates the exact field geometry while leaving image sampling and gradient compositing to Core Animation.
    override package func updateLayer() {
        guard let layer, bounds.width > 0, bounds.height > 0 else { return }
        let painter = painter
        let base = painter.base
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if backdrop.superlayer !== layer {
            layer.insertSublayer(backdrop, at: 0)
            backdrop.isGeometryFlipped = true
            backdrop.masksToBounds = true
            linear.contentsFormat = .RGBA16Float
            conic.contentsFormat = .RGBA16Float
            backdrop.addSublayer(linear)
            backdrop.addSublayer(conic)
        }
        backdrop.frame = bounds
        backdrop.backgroundColor = painter.baseColour(at: CGPoint(x: bounds.midX, y: bounds.midY)).color.cgColor
        if let image = painter.baseTexture {
            linear.isHidden = true
            conic.isHidden = false
            if conic.contents as AnyObject? !== image { conic.contents = image }
            let side = max(bounds.width, bounds.height)
            conic.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            conic.position = CGPoint(x: bounds.midX, y: bounds.midY)
            conic.setAffineTransform(CGAffineTransform(scaleX: painter.conditions.direction == .rightToLeft ? -1 : 1, y: -1))
        } else {
            conic.isHidden = true
            linear.isHidden = false
            linear.frame = bounds
            let line = painter.gradientLine
            linear.startPoint = CGPoint(x: line.start.x / bounds.width, y: line.start.y / bounds.height)
            linear.endPoint = CGPoint(x: line.end.x / bounds.width, y: line.end.y / bounds.height)
            linear.colors = base.stops.map { $0.colour.value.color.cgColor }
            linear.locations = base.stops.map { NSNumber(value: $0.location) }
        }
        let placed = painter.lifts
        while lifts.count > placed.count { lifts.removeLast().removeFromSuperlayer() }
        while lifts.count < placed.count {
            let layer = CALayer()
            layer.contentsFormat = .RGBA16Float
            backdrop.addSublayer(layer)
            lifts.append(layer)
        }
        for (layer, lift) in zip(lifts, placed) {
            let image = FieldPainter.liftTexture(for: lift)
            if layer.contents as AnyObject? !== image { layer.contents = image }
            layer.bounds = CGRect(origin: .zero, size: CGSize(width: 2 * lift.radii.width, height: 2 * lift.radii.height))
            layer.position = lift.centre
        }
        recordArtworkUpdate()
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
    package var showsModal: Bool {
        subviews.contains(where: Self.isModal)
    }

    /// Whether `view` is an in-window modal showing: a dim layer not already fading out, or the media viewer.
    private static func isModal(_ view: NSView) -> Bool {
        (view as? ModalScrimView).map { !$0.leaving } ?? (view is MediaViewerView)
    }

    /// What assistive applications reach in the field: only the dim layer of an in-window modal while one shows over it
    /// (Delete Message, `ModalScrimView`) or the media viewer (`MediaViewerView`, DESIGN.md C71), so VoiceOver stays
    /// inside it as the mouse and the keyboard do; otherwise the field's content.
    override package func accessibilityChildren() -> [Any]? {
        if let scrim = subviews.last(where: Self.isModal) {
            return [scrim]
        }
        // A split divider's stop is read inside its split group (K7), not beside it.
        return super.accessibilityChildren()?.filter { ($0 as? SplitDividerFocusStop)?.accessibilityHost == nil }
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
}

/// The list pane's frost (DESIGN.md 2.9.5): the field mixed toward `listWash` at the same window point, drawn, not
/// sampled. It fills the sidebar item's whole area: the frost inside the rounded pane and the unmixed field outside its
/// corners, so no pixel of the system material shows. Rows draw on it exactly; nothing in it is vibrant.
package final class ListWashView: WindowFieldSurface, FieldDrawer {
    /// The window chooses an opaque neutral backing for its Direct Messages destination in light mode.
    package var sidebarPalette = SidebarPalette.workspace {
        didSet { if sidebarPalette != oldValue { needsDisplay = true } }
    }
    private let washLayer = CALayer()
    private let tintLayer = CAGradientLayer()
    private let washClip = CAShapeLayer()
    private let rimLayer = CAShapeLayer()
    private let rimExclusion = CAShapeLayer()
    /// The shared state.
    package let state: FieldState
    /// The window's field, whose coordinates the wash evaluates in.
    package weak var field: FieldView?
    /// The pane's corners, as the leading pane takes them (2.4): the two leading corners in Slack's container, the top
    /// leading corner only edge to edge.
    package var corners: PaneCorners = .floating {
        didSet { if corners != oldValue { needsDisplay = true } }
    }

    /// A wash drawing from `state` over `field`.
    package init(state: FieldState, field: FieldView, frame: CGRect = .zero) {
        self.state = state
        self.field = field
        super.init(frame: frame, opaque: false)
        // Keep the wash's premultiplied colour through compositing over the field.
        layer?.contentsFormat = .RGBA16Float
        artwork = { [weak self] in self?.washArtwork }
        state.register(self)
    }

    /// Washes are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    override package var wantsUpdateLayer: Bool { field != nil }

    private func canCompositeWash() -> Bool {
        guard let baseField = field, isDescendant(of: baseField) else { return false }
        return true
    }

    /// The wash is a tint over the field at the same window point. Clip and stroke it in its own coordinates.
    override package func updateLayer() {
        guard let layer, canCompositeWash() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layer.contents != nil { layer.contents = nil }
        if washLayer.superlayer !== layer {
            layer.insertSublayer(washLayer, at: 0)
            washLayer.isGeometryFlipped = true
            washLayer.addSublayer(tintLayer)
            washLayer.mask = washClip
            layer.insertSublayer(rimLayer, at: 1)
            rimLayer.isGeometryFlipped = true
        }
        washLayer.isHidden = false
        let pane = CGRect(origin: .zero, size: bounds.size)
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        washLayer.frame = bounds
        washClip.frame = pane
        washClip.path = corners.path(in: pane, leftToRight: leftToRight)
        tintLayer.frame = pane
        tintLayer.startPoint = CGPoint(x: 0.5, y: 0)
        tintLayer.endPoint = CGPoint(x: 0.5, y: 1)
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: state.options.contrast)
        switch sidebarPalette.painting(in: appearance) {
        case .workspace:
            switch painter.wash {
            case .opaque(let colour):
                tintLayer.colors = [colour.value.color.cgColor, colour.value.color.cgColor]
                tintLayer.locations = nil
            case .stops(let stops):
                tintLayer.colors = stops.map { $0.colour.value.color.cgColor }
                tintLayer.locations = stops.map { NSNumber(value: $0.location) }
            }
        case .directMessages, .homePeek:
            let colour = DirectMessagesPalette.color(.surface, dark: appearance.isDark, increasedContrast: appearance.isHighContrast).cgColor
            tintLayer.colors = [colour, colour]
            tintLayer.locations = nil
        }
        rimLayer.frame = bounds
        if let rim = rim(leftToRight: leftToRight) {
            rimLayer.isHidden = false
            rim.configure(stroke: rimLayer, exclusion: rimExclusion, in: pane)
            tintLayer.mask = rimExclusion
        } else {
            rimLayer.isHidden = true
            tintLayer.mask = nil
        }
        recordArtworkUpdate()
    }

    override package func draw(_ dirtyRect: CGRect) {
        if FormKit.window(of: self)?.isVisible == true, canCompositeWash() {
            // AppKit can request a drawing pass outside resize tracking and replay it during the drag.
            updateLayer()
            return
        }
        if !washLayer.isHidden || !rimLayer.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            washLayer.isHidden = true
            rimLayer.isHidden = true
            CATransaction.commit()
        }
        super.draw(dirtyRect)
    }

    /// A move redraws the wash too: the field under it is another part of the window.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        let changed = newOrigin != frame.origin
        super.setFrameOrigin(newOrigin)
        if changed {
            needsDisplay = true
        }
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

    /// Supplies the field-aligned wash and the inside rim in the current appearance.
    private var washArtwork: WindowFieldArtwork {
        let pane = paneRectInField
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        let painter = painter
        return WindowFieldArtwork(
            background: painter.draw(in:rect:),
            pane: WindowFieldPane(
                frame: pane, clip: corners.path(in: pane, leftToRight: leftToRight),
                rim: rim(leftToRight: leftToRight), paint: paintWash))
    }

    /// Paints the workspace wash or a neutral surface through the field-aligned pane clip.
    private func paintWash(in context: CGContext, paneRect: CGRect, clip: CGPath) {
        let appearance = sidebarPalette.appearance(effectiveAppearance, contrast: state.options.contrast)
        switch sidebarPalette.painting(in: appearance) {
        case .workspace:
            painter.drawWash(in: context, paneRect: paneRect, clip: clip)
        case .directMessages, .homePeek:
            context.saveGState()
            context.addPath(clip)
            context.clip()
            DirectMessagesPalette.drawSurface(in: context, rect: paneRect, dark: appearance.isDark, increasedContrast: appearance.isHighContrast)
            context.restoreGState()
        }
    }

    /// The dark rim in Slack's container outside Increase Contrast: round the pane's outline, the divider before the card
    /// that follows it included (that card leaves its leading rim open).
    private func rim(leftToRight: Bool) -> WindowFieldRim? {
        let appearance = DesignAppearance(effectiveAppearance, contrast: state.options.contrast)
        guard corners == .floating, appearance.isDark, !appearance.isHighContrast, FabricColor.draws(.containerRim, in: appearance),
            let width = ColourRole.containerRim.strokeWidth(in: appearance)
        else {
            return nil
        }
        return WindowFieldRim(
            leftToRight: leftToRight, radius: FabricMetric[.cardRadius], width: width,
            colour: FabricColor.resolved(.containerRim, in: appearance).color.cgColor)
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
            return FloatingCardSurface.path(
                in: rect, radii: CornerRadii(topLeading: radius, topTrailing: 0, bottomLeading: radius, bottomTrailing: 0), flipped: true, leftToRight: leftToRight)
        case .edgeToEdge:
            return FloatingCardSurface.path(
                in: rect, radii: CornerRadii(topLeading: radius, topTrailing: 0, bottomLeading: 0, bottomTrailing: 0), flipped: true, leftToRight: leftToRight)
        }
    }
}
