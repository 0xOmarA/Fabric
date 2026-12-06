package import AppKit

/// The date pill and divider measurements (DESIGN C45, SM41). The transcript supplies its date divider token.
nonisolated package struct DatePillMetrics {
    /// The height the divider occupies in the document.
    package let dividerHeight: CGFloat
    /// The pill's height, including its edge.
    package let pillHeight: CGFloat
    /// The size and slot width of the chevron.
    package static let chevronSide: CGFloat = 13
    /// The width of the divider rule and pill edge.
    static let ruleHeight: CGFloat = 1
    /// The distance from the leading edge to the label.
    static let labelInset: CGFloat = 16
    /// The space between the label and chevron.
    static let labelToChevron: CGFloat = 4
    /// The distance from the chevron to the trailing edge.
    static let endInset: CGFloat = 8
    /// The allowance beyond the measured label width.
    static let labelWidthAllowance: CGFloat = 1
    /// The allowance beyond the font's typographic height.
    static let labelHeightAllowance: CGFloat = 2

    /// Takes the divider and pill heights from the transcript's measured token.
    package init(dividerHeight: CGFloat, pillHeight: CGFloat) {
        self.dividerHeight = dividerHeight
        self.pillHeight = pillHeight
    }

    /// The pill sits on the date divider's rule, its middle on the rule's top edge as Slack's.
    package var inlineTop: CGFloat { (ruleTop + Self.ruleHeight / 2 - pillHeight / 2).rounded(.down) }

    /// The rule's top, on a whole point.
    private var ruleTop: CGFloat { ((dividerHeight - Self.ruleHeight) / 2).rounded(.down) }

    /// The divider's rule in a column of the proposed width.
    package func rule(width: CGFloat) -> CGRect {
        CGRect(x: 0, y: ruleTop, width: width, height: Self.ruleHeight)
    }

    /// Whether the inline pill clears the top strip taken by transcript controls.
    package func inlineClearsCover(separatorTop: CGFloat, viewportTop: CGFloat, cover: CGFloat) -> Bool {
        separatorTop + inlineTop >= viewportTop + cover
    }

    /// Where the stuck pill's edge stands under the list's top edge, as Slack's sticky divider sets its pill.
    package static let stickyInset: CGFloat = 5

    /// How far above a row's top the list looks for the day the stuck pill names: the row whose own pill has just
    /// reached the stuck place.
    package var stickyProbe: CGFloat { Self.stickyInset - inlineTop }

    /// The stuck pill's top in viewport coordinates once its divider's own pill has passed the stuck place, or nil while
    /// the next day's pill comes within a pill of it: that pill takes over, as Slack's list swaps one stuck pill for the
    /// next without pushing it.
    package func stickyTop(separatorTop: CGFloat, nextSeparatorTop: CGFloat?, viewportTop: CGFloat) -> CGFloat? {
        guard separatorTop + inlineTop < viewportTop + Self.stickyInset else {
            return nil
        }
        if let next = nextSeparatorTop, next + inlineTop < viewportTop + Self.stickyInset + pillHeight {
            return nil
        }
        return Self.stickyInset
    }
}

/// The shadow resolved for the current appearance. Increased contrast can omit it.
package struct DatePillShadow {
    /// The shadow's displacement in a flipped graphics context.
    package let offset: CGSize
    /// The shadow's blur radius.
    package let blur: CGFloat
    /// The shadow colour with its alpha.
    package let colour: NSColor

    /// Creates a shadow from resolved design tokens.
    package init(offset: CGSize, blur: CGFloat, colour: NSColor) {
        self.offset = offset
        self.blur = blur
        self.colour = colour
    }
}

/// The date pill's colours in the drawing appearance.
package struct DatePillPalette {
    /// The day and chevron ink.
    package let ink: NSColor
    /// The capsule fill.
    package let fill: NSColor
    /// The solid floating capsule under Reduce Transparency.
    package let floatingFill: NSColor?
    /// The capsule edge and divider rule.
    package let edge: NSColor
    /// The optional capsule shadow.
    package let shadow: DatePillShadow?

    /// Creates the palette from the host's design tokens.
    package init(ink: NSColor, fill: NSColor, edge: NSColor, shadow: DatePillShadow? = nil, floatingFill: NSColor? = nil) {
        self.ink = ink
        self.fill = fill
        self.floatingFill = floatingFill
        self.edge = edge
        self.shadow = shadow
    }
}

/// One measured date pill in its host's flipped coordinates. Layout, painting and collision checks use these frames.
nonisolated package struct DatePillLayout: Equatable {
    /// The label already formatted for the day and locale.
    package let label: String
    /// The capsule including the edge.
    package let frame: CGRect
    /// The label's line rectangle.
    package let labelFrame: CGRect
    /// The chevron slot.
    package let chevronFrame: CGRect
    /// The direction used to place the label and chevron.
    package let direction: NSUserInterfaceLayoutDirection
}

/// The date pill's placements. An inline divider can keep its rule while a viewport overlay covers or replaces its pill.
nonisolated package enum DatePillPresentation: Equatable {
    /// The rule and, when supplied, the inline pill.
    case divider(rule: CGRect, pill: DatePillLayout?)
    /// The pill alone, clipped at the viewport edge.
    case sticky(DatePillLayout)
    /// Neither the rule nor the pill.
    case hidden

    /// The layout this placement draws, if any.
    package var pill: DatePillLayout? {
        switch self {
        case .divider(_, let layout): layout
        case .sticky(let layout): layout
        case .hidden: nil
        }
    }
}

/// A permitted command in a date pill's native menu.
package struct DatePillAction {
    /// The localized command name.
    package let title: String
    /// An available action, or nil for an item unavailable in the current state.
    package let run: (() -> Void)?
    /// The menu item's identifier, which a host's menu card reads (a section heading).
    package let identifier: NSUserInterfaceItemIdentifier?

    /// A command with a handler when the host can honour it.
    package init(_ title: String, identifier: NSUserInterfaceItemIdentifier? = nil, run: (() -> Void)?) {
        self.title = title
        self.identifier = identifier
        self.run = run
    }
}

/// Displays both date placements and exposes one menu target at the measured capsule.
package final class DatePillView: NSView {
    /// The component's measurements.
    package let metrics: DatePillMetrics
    /// The font used for measurement and drawing.
    private let font: NSFont
    /// The configured chevron image.
    private let chevron: NSImage?
    /// Resolves all date ink at draw time.
    private let palette: (NSAppearance) -> DatePillPalette
    /// The most recent presentation.
    package private(set) var presentation = DatePillPresentation.hidden
    /// The C45 material treatment used only by the floating control.
    package enum Material: Equatable {
        /// The divider or a floating pill in a limited conversation.
        case content
        /// The native floating glass treatment.
        case glass
        /// The solid floating fall-back for Reduce Transparency.
        case opaque
    }

    /// The appearance treatment chosen for the current floating placement.
    package private(set) var material: Material = .content
    /// The glass is bounded by the same capsule frame as the label and input.
    private let glass = NSGlassEffectView()
    /// The date and chevron painted above the native glass.
    private lazy var glassLabels = makeGlassLabels()
    /// The date’s pending linger or departure fade.
    private var departure: Task<Void, Never>?
    /// Whether a fade is underway and the old button has stopped taking input.
    package private(set) var isDeparting = false
    /// A presentation-only crossfade leaving the model frame and clip unchanged.
    private static let fadeKey = "opacity"
    /// The native command target occupying precisely the visible capsule.
    private let button = DatePillMenuButton(frame: .zero)
    /// The capability-approved sections read when the menu is opened.
    package var menuSource: (() -> [[DatePillAction]])? {
        didSet { placeButton() }
    }
    /// How every pill shows its menu unless one is given its own: the host's menu card, else the system's pop-up; the
    /// last argument is called once the menu has closed.
    package static var defaultMenuPresenter: (NSMenu, CGPoint, NSView, @escaping () -> Void) -> Void = { menu, point, view, closed in
        menu.popUp(positioning: nil, at: point, in: view)
        closed()
    }
    /// The menu presenter, replaceable by an offscreen gallery witness; it calls its last argument once the menu closed.
    package var menuPresenter: ((NSMenu, CGPoint, NSView, @escaping () -> Void) -> Void)?
    /// Whether the menu is tracking and already owns the press.
    private var menuIsOpen = false
    /// The host can resume the resting timer after the native menu has dismissed.
    package var didCloseMenu: (() -> Void)?
    /// Whether the native control is still holding this press inside the pill.
    private var isHeld = false
    /// The gap between the capsule and its native menu.
    private static let menuGap: CGFloat = 4

    /// Creates a hidden date with the host's design styles.
    package init(metrics: DatePillMetrics, font: NSFont, chevron: NSImage?, palette: @escaping (NSAppearance) -> DatePillPalette) {
        self.metrics = metrics
        self.font = font
        self.chevron = chevron
        self.palette = palette
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        setAccessibilityElement(false)
        glass.isHidden = true
        glass.contentView = glassLabels
        addSubview(glass)
        button.isHidden = true
        button.isBordered = false
        button.reach = .local
        button.activatesFocusedReturn = true
        if let cell = button.cell as? DatePillMenuCell {
            cell.button = button
            cell.heldDidChange = { [weak self] held in
                self?.isHeld = held
                self?.refreshInk()
            }
        }
        button.title = ""
        button.target = self
        button.action = #selector(openMenu(_:))
        button.setAccessibilityRole(.popUpButton)
        button.cell?.setAccessibilityRole(.popUpButton)
        addSubview(button)
    }

    /// Created by its host, with design styles.
    package required init?(coder: NSCoder) { nil }

    /// Layout starts at the top.
    override package var isFlipped: Bool { true }

    /// The date shown in this placement, if any.
    package var label: String? { presentation.pill?.label }

    /// The one accessible pop-up button, when this placement can open its date menu.
    package var menuButton: NSButton? {
        button.isHidden ? nil : button
    }

    /// The full capsule takes a click. The rule and the area around the capsule leave it to the transcript.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === button ? hit : nil
    }

    /// Measures the inline divider in the view's bounds. A nil label keeps the rule alone.
    package func divider(label: String?) -> DatePillPresentation {
        .divider(rule: metrics.rule(width: bounds.width), pill: label.map { measure(label: $0, top: metrics.inlineTop) })
    }

    /// Measures the label and positions the pill in the view's bounds. Use the result for both occlusion and display.
    package func measure(label: String, top: CGFloat) -> DatePillLayout {
        let labelWidth = ceil((label as NSString).size(withAttributes: [.font: font]).width) + DatePillMetrics.labelWidthAllowance
        let labelHeight = ceil(font.ascender - font.descender)
        let width = DatePillMetrics.labelInset + labelWidth + DatePillMetrics.labelToChevron
            + DatePillMetrics.chevronSide + DatePillMetrics.endInset
        let pill = CGRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: metrics.pillHeight)
        // The label's capitals on the pill's middle (`CenteredTextTests`: centring the line's box put them off it).
        let line = CGRect(
            x: pill.minX + DatePillMetrics.labelInset, y: SetupEditorLine.halfPoint(pill.midY - SetupEditorLine.capitalsMiddle(of: font)),
            width: labelWidth, height: labelHeight + DatePillMetrics.labelHeightAllowance)
        let glyph = CGRect(
            x: line.maxX + DatePillMetrics.labelToChevron, y: pill.minY, width: DatePillMetrics.chevronSide, height: pill.height)
        return DatePillLayout(
            label: label, frame: mirrored(pill), labelFrame: mirrored(line), chevronFrame: mirrored(glyph),
            direction: userInterfaceLayoutDirection)
    }

    /// Detaches the same face into the floating treatment; changes to the clip do not start another fade.
    package func showFloating(_ layout: DatePillLayout, material: Material, fadeSeconds: TimeInterval) {
        let appearing = presentation.pill == nil || self.material != material
        if self.material != material {
            self.material = material
            refreshGlass()
        }
        show(.sticky(layout))
        if appearing && fadeSeconds > 0 {
            animateOpacity(from: 0, to: 1, seconds: fadeSeconds)
            if material == .glass {
                animateMaterial(seconds: fadeSeconds)
            }
        }
    }

    /// The outgoing content fill dissolves above the native glass without moving its label.
    private func animateMaterial(seconds: TimeInterval) {
        let transition = CABasicAnimation(keyPath: "backgroundColor")
        transition.fromValue = palette(effectiveAppearance).fill.cgColor
        transition.toValue = NSColor.clear.cgColor
        transition.duration = seconds
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        glassLabels.layer?.add(transition, forKey: "backgroundColor")
    }

    /// A clear pill at rest remains in place for the grace period, then releases its native hit target and fades.
    package func linger(
        wait: @escaping @MainActor () async throws -> Void, fade: @escaping @MainActor () async throws -> Void,
        fadeSeconds: TimeInterval, ended: @escaping @MainActor () -> Void
    ) {
        guard !menuIsOpen, departure == nil, presentation.pill != nil else { return }
        departure = ComponentTask.start { [weak self] in
            do {
                try await wait()
                guard let self, !Task.isCancelled else { return }
                if fadeSeconds > 0 {
                    self.isDeparting = true
                    self.placeButton()
                    self.animateOpacity(from: 1, to: 0, seconds: fadeSeconds)
                    try await fade()
                    guard !Task.isCancelled else { return }
                }
                self.departure = nil
                self.show(.hidden)
                ended()
            } catch {
                return
            }
        }
    }

    /// A released pill takes its pending linger with it, so no wait on the host's clock outlives the transcript.
    isolated deinit {
        departure?.cancel()
    }

    /// Reopening or scrolling cancels the timer without replacing the mounted capsule.
    package func cancelLinger() {
        guard departure != nil || isDeparting else { return }
        departure?.cancel()
        departure = nil
        isDeparting = false
        layer?.removeAnimation(forKey: Self.fadeKey)
        placeButton()
    }

    /// Animates the layer’s presentation while leaving placement in the viewport’s hands.
    private func animateOpacity(from: CGFloat, to: CGFloat, seconds: TimeInterval) {
        let fade = CABasicAnimation(keyPath: Self.fadeKey)
        fade.fromValue = from
        fade.toValue = to
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if to == 0 {
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
        }
        layer?.add(fade, forKey: Self.fadeKey)
    }

    /// Replaces the measured presentation at the same view identity.
    package func show(_ presentation: DatePillPresentation) {
        if case .hidden = presentation {
            cancelLinger()
            material = .content
            layer?.removeAnimation(forKey: Self.fadeKey)
        }
        guard presentation != self.presentation else {
            return
        }
        self.presentation = presentation
        isHidden = presentation == .hidden
        if case .sticky = presentation {
            clipsToBounds = true
        } else {
            clipsToBounds = false
        }
        refreshGlass()
        placeButton()
        needsDisplay = true
    }

    /// Fits the native material into the measured capsule rather than the full viewport strip.
    private func refreshGlass() {
        guard case .sticky(let pill) = presentation, material == .glass else {
            glass.isHidden = true
            glassLabels.layer?.removeAnimation(forKey: "backgroundColor")
            needsDisplay = true
            return
        }
        glass.frame = pill.frame
        glass.cornerRadius = pill.frame.height / 2
        glassLabels.frame = glass.bounds
        glassLabels.layer?.cornerRadius = glass.cornerRadius
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.isHidden = false
        glassLabels.needsDisplay = true
        needsDisplay = true
    }

    /// Runs `draw` (a picture of the window drawn with `cacheDisplay`) with a floating glass pill painted as its opaque
    /// capsule, the fill used where transparency is reduced: `cacheDisplay` does not draw the native glass, so the picture
    /// showed the date without its capsule. The glass comes back before this returns, in the same turn.
    package func paintingOpaque(_ draw: () -> Void) {
        guard material == .glass, case .sticky = presentation else {
            draw()
            return
        }
        material = .opaque
        refreshGlass()
        draw()
        material = .glass
        refreshGlass()
    }

    /// Gives the native control the exact rectangle and name used by the painted face.
    private func placeButton() {
        guard !isDeparting, menuSource != nil, let pill = presentation.pill else {
            button.isHidden = true
            return
        }
        button.frame = pill.frame
        button.setAccessibilityLabel(pill.label)
        button.cell?.setAccessibilityLabel(pill.label)
        button.isHidden = false
    }

    /// Opens the capability-approved commands beneath the same capsule through mouse, keyboard or VoiceOver.
    @objc private func openMenu(_ sender: NSButton) {
        guard !menuIsOpen, !sender.isHiddenOrHasHiddenAncestor, let pill = presentation.pill, let menuSource else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for section in menuSource() where !section.isEmpty {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            for entry in section {
                let item = NSMenuItem(title: entry.title, action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.run
                item.isEnabled = entry.run != nil
                item.identifier = entry.identifier
                menu.addItem(item)
            }
        }
        guard !menu.items.isEmpty else { return }
        cancelLinger()
        menuIsOpen = true
        refreshInk()
        let present = menuPresenter ?? Self.defaultMenuPresenter
        present(menu, CGPoint(x: pill.frame.minX, y: pill.frame.maxY + Self.menuGap), self) { [weak self] in
            guard let self else { return }
            self.menuIsOpen = false
            self.isHeld = false
            self.refreshInk()
            self.didCloseMenu?()
        }
    }

    /// Performs the command bound when the currently open menu was constructed.
    @objc private func choose(_ sender: NSMenuItem) {
        guard sender.isEnabled, let run = sender.representedObject as? () -> Void else { return }
        run()
    }

    /// Ink follows the effective appearance, including while the view is reused.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshInk()
    }

    /// Refreshes the face whether the label is on the transcript or on its floating material.
    private func refreshInk() {
        needsDisplay = true
        glassLabels.needsDisplay = true
    }

    /// Paints the divider rule and pill in that order, using the measured rectangles.
    override package func draw(_ dirtyRect: NSRect) {
        let colours = palette(NSAppearance.currentDrawing())
        if case .divider(let rule, _) = presentation {
            colours.edge.setFill()
            NSBezierPath(rect: rule).fill()
        }
        guard let pill = presentation.pill else {
            return
        }
        guard glass.isHidden else { return }
        drawShell(at: pill.frame, colours: colours)
        drawChevron(at: pill.chevronFrame, ink: colours.ink)
        drawLabel(pill, ink: colours.ink)
    }

    /// The label layer that draws through this pill while the pill lives.
    private func makeGlassLabels() -> DatePillGlassLabels {
        DatePillGlassLabels { [weak self] in self?.drawGlassLabels() }
    }

    /// The material hosts the same glyphs at the exact same points as its content counterpart, only while the glass shows:
    /// a picture of the window drawn with `cacheDisplay` (the conversation pane's picture while it switches) drew the
    /// hidden glass's labels at the pill's origin made zero, a second date at the pane's leading edge on every divider's
    /// line (the owner's recording of 2026-11-24).
    private func drawGlassLabels() {
        guard !glass.isHidden, material == .glass, case .sticky = presentation else { return }
        guard let pill = presentation.pill, let context = NSGraphicsContext.current?.cgContext else { return }
        let colours = palette(NSAppearance.currentDrawing())
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: -pill.frame.minX, y: -pill.frame.minY)
        drawEdge(at: pill.frame, colours: colours)
        drawChevron(at: pill.chevronFrame, ink: colours.ink)
        drawLabel(pill, ink: colours.ink)
    }

    /// Reflects a left-to-right frame when the host lays out from the right.
    private func mirrored(_ rect: CGRect) -> CGRect {
        guard userInterfaceLayoutDirection == .rightToLeft else {
            return rect
        }
        return CGRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// Fills the capsule and draws the edge inside its measured bounds.
    private func drawShell(at frame: CGRect, colours: DatePillPalette) {
        let radius = frame.height / 2
        let shell = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        let fill = material == .opaque ? colours.floatingFill ?? colours.fill : colours.fill
        fill.setFill()
        if let shadow = colours.shadow, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setShadow(offset: shadow.offset, blur: shadow.blur, color: shadow.colour.cgColor)
            shell.fill()
            context.restoreGState()
        }
        shell.fill()
        drawEdge(at: frame, colours: colours)
    }

    /// Keeps the capsule legible in either placement and distinguishes a held press; an open menu keeps the resting edge, as Slack's.
    private func drawEdge(at frame: CGRect, colours: DatePillPalette) {
        let halfEdge = DatePillMetrics.ruleHeight / 2
        (isHeld ? colours.ink : colours.edge).setStroke()
        let inset = frame.insetBy(dx: halfEdge, dy: halfEdge)
        let insideRadius = max(frame.height / 2 - halfEdge, 0)
        let edge = NSBezierPath(roundedRect: inset, xRadius: insideRadius, yRadius: insideRadius)
        edge.lineWidth = DatePillMetrics.ruleHeight
        edge.stroke()
    }

    /// Centres the template chevron at its measured slot and resolves the tint.
    private func drawChevron(at frame: CGRect, ink: NSColor) {
        guard let chevron else {
            return
        }
        let size = chevron.size
        let target = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        let tinted = NSImage(size: size, flipped: false) { @Sendable rect in
            chevron.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Draws the day at the leading edge of its measured line.
    private func drawLabel(_ pill: DatePillLayout, ink: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = pill.direction == .rightToLeft ? .right : .left
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        (pill.label as NSString).draw(with: pill.labelFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}

/// The date face gets AppKit’s tracking updates and a focus ring around the visible capsule.
private final class DatePillMenuButton: ActionButtonView {
    /// The shared cell keeps native mouse tracking and reports the pressed appearance.
    override class var cellClass: AnyClass? {
        get { DatePillMenuCell.self }
        set {}
    }

    /// Acknowledges an accessible press before AppKit begins tracking the native menu.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor, action != nil, target != nil else { return false }
        ComponentTask.start { [weak self] in
            guard let self, self.isEnabled, !self.isHiddenOrHasHiddenAncestor else { return }
            _ = self.sendAction(self.action, to: self.target)
        }
        return true
    }

    /// Draws the focus mask exactly around the measured target.
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    /// The focus mask has the same frame as the button.
    override var focusRingMaskBounds: CGRect { bounds }
}

/// Forwards the cell-backed accessibility element's press to its native control.
private final class DatePillMenuCell: NativeHeldButtonCell {
    /// The mounted control owns the cell and keeps its menu action.
    weak var button: DatePillMenuButton?

    /// Acknowledges the same action as the view-backed accessibility element.
    override func accessibilityPerformPress() -> Bool {
        button?.accessibilityPerformPress() == true
    }
}

/// Passive labels inside the native floating treatment.
private final class DatePillGlassLabels: NSView {
    /// Draws the date and chevron in their measured positions.
    private let paint: () -> Void

    /// The glass uses the date component’s measured label painter.
    init(_ paint: @escaping () -> Void) {
        self.paint = paint
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    /// Created by its date capsule only.
    required init?(coder: NSCoder) { nil }

    /// Labels use the top-leading coordinates of the inline pill.
    override var isFlipped: Bool { true }

    /// Draws the current date and chevron above the native material.
    override func draw(_ dirtyRect: NSRect) { paint() }

    /// The native button above this surface handles input.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
