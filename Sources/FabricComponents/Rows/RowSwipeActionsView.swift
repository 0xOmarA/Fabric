package import AppKit

/// The solid actions exposed when a conversation slides across its row (the owner's report 6 of 2026-11-22: the
/// labels did not sit in the middle of their coloured areas, the icon touched the area's edge and each area had its own
/// width). Every action takes the same width, the widest action's; its icon and title are one group, centred across
/// and down its area, the title's capitals on the area's middle; the strip lies in the row's plate and takes its
/// corners (`cornerRadius`), so the actions read as the row's own.
package final class RowSwipeActionsView: NSView {
    /// A command with measured text and optional glyph, its surface and its native activation.
    package struct Action {
        /// Title read and drawn by the native button.
        let title: String
        /// The optional icon shown before the title.
        let image: NSImage?
        /// The command's full-height background and title ink.
        let fill: NSColor
        /// The title and icon colour over the solid background.
        let ink: NSColor
        /// The command to dispatch on release or accessibility press.
        let perform: @MainActor () -> Void
        /// Whether others see what the command does (Leave): its button then takes no first click from another app.
        let reachesOthers: Bool

        /// Supplies the command's complete presentation and activation.
        package init(
            title: String, image: NSImage?, fill: NSColor, ink: NSColor, reachesOthers: Bool = false, perform: @escaping @MainActor () -> Void
        ) {
            self.title = title
            self.image = image
            self.fill = fill
            self.ink = ink
            self.reachesOthers = reachesOthers
            self.perform = perform
        }
    }

    /// Frames in writing order while the action surface moves in and the conversation gives it space.
    nonisolated package struct Reveal {
        /// The action surface, which extends beyond the clipped row until fully open.
        package let actions: CGRect
        /// The trailing edge available to the existing row content.
        private let contentEnd: CGFloat
        /// Translation of the conversation away from the action edge.
        private let shift: CGFloat

        /// A leading-edge action pushes the content along. A trailing reveal stops the slide before the identity clips.
        /// `bounds` is the lane the actions open in: the row's plate.
        package init(in bounds: CGRect, leading: Bool, width: CGFloat, distance: CGFloat, travel: CGFloat, gap: CGFloat) {
            let reveal = min(distance, width)
            let actionStart = leading ? bounds.minX + reveal - width : bounds.maxX - reveal
            actions = CGRect(x: actionStart, y: bounds.minY, width: width, height: bounds.height)
            contentEnd = leading ? bounds.maxX : max(bounds.maxX - reveal - gap, bounds.minX)
            shift = leading ? reveal : -min(reveal, travel)
        }

        /// Text loses width at its tail. A mark or picture keeps its full shape or moves out of view.
        package func frame(for frame: CGRect, truncates: Bool) -> CGRect {
            let translated = frame.offsetBy(dx: shift, dy: 0)
            let available = max(contentEnd - translated.minX, 0)
            let width = truncates ? min(translated.width, available) : (translated.width <= available ? translated.width : 0)
            return CGRect(x: translated.minX, y: translated.minY, width: width, height: translated.height)
        }
    }

    /// The actual controls, in visual left-to-right order.
    package private(set) var buttons: [NSButton] = []
    /// Commands in the same order as the native buttons.
    private let actions: [Action]
    /// The titles' font.
    private let font: NSFont
    /// The room on either side of an action's icon and title.
    package static let padding: CGFloat = 12
    /// The room between an action's icon and its title.
    package static let iconGap: CGFloat = 5
    /// The room on either side of a title when the strip is too narrow for the padding and the icons.
    private static let compactPadding: CGFloat = 6
    /// The least room on either side of a title: on a sidebar too narrow for equal actions, where each takes its own
    /// words, and inside a narrow action, whose title is cut only when it does not fit between these.
    fileprivate static let tightPadding: CGFloat = 2
    /// The narrowest an action becomes while its words still fit, so it stays easy to hit.
    private static let minimumActionWidth: CGFloat = 64
    /// Exposes the first part of the conversation name, including room for its ellipsis.
    private static let readableTitleWidth: CGFloat = 72
    /// Protects a shorter prefix when several localized commands need more of the row.
    private static let minimumTitleWidth: CGFloat = 42

    /// The corners of the strip, the row plate's.
    package var cornerRadius: CGFloat = 0 {
        didSet {
            layer?.cornerRadius = cornerRadius
        }
    }

    /// Mounts one native button per action, drawn by `SwipeActionButton`, titles in `font`, its corners rounded by
    /// `cornerRadius` to match the row it slides under.
    package init(actions: [Action], font: NSFont, cornerRadius: CGFloat = 0) {
        self.actions = actions
        self.font = font
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        self.cornerRadius = cornerRadius
        setAccessibilityElement(false)
        buttons = actions.enumerated().map { index, action in
            let button = SwipeActionButton(action: action, font: font)
            button.tag = index
            button.target = self
            button.action = #selector(pressed(_:))
            addSubview(button)
            return button
        }
    }

    /// A swipe action group always has a supplied set of commands.
    package required init?(coder: NSCoder) { nil }

    /// The width every action takes when the strip has room: the widest action's icon, title and padding.
    private var naturalActionWidth: CGFloat {
        let widest = buttons.compactMap { ($0 as? SwipeActionButton)?.naturalWidth }.max() ?? 0
        return max(Self.minimumActionWidth, widest)
    }

    /// The width every action needs, all alike, for the widest whole title.
    private var equalActionWidth: CGFloat {
        (buttons.compactMap { ($0 as? SwipeActionButton)?.titleWidth }.max() ?? 0) + 2 * Self.compactPadding
    }

    /// Each action's own whole title with the tight padding, for a sidebar too narrow for equal actions.
    private var tightWidths: [CGFloat] {
        buttons.map { (($0 as? SwipeActionButton)?.titleWidth ?? 0) + 2 * Self.tightPadding }
    }

    /// Natural strip width, with room for every translated title and its glyph, every action as wide as the widest.
    package var measuredWidth: CGFloat {
        naturalActionWidth * CGFloat(buttons.count)
    }

    /// The narrowest strip of equal actions that still shows every title whole.
    private var equalWidth: CGFloat {
        equalActionWidth * CGFloat(buttons.count)
    }

    /// Leaves room for the leading parts and title, while preserving room for the commands' words where possible: equal
    /// actions where they fit beside the shorter title prefix, otherwise each action as wide as its own words.
    package func width(in row: CGFloat, titleInset: CGFloat) -> CGFloat {
        let available = max(row - titleInset, 0)
        let room = max(available - Self.minimumTitleWidth, 0)
        let textOnly = equalWidth <= room ? equalWidth : min(tightWidths.reduce(0, +), room)
        return min(measuredWidth, max(textOnly, available - Self.readableTitleWidth))
    }

    /// The native button under a visible point, using its full painted bounds.
    package func button(at point: CGPoint) -> NSButton? {
        buttons.first { $0.frame.contains(point) }
    }

    /// Lays the actions side by side for the strip's full height, each the same width while every title fits whole that
    /// way, otherwise each as wide as its own words (a very narrow sidebar); an action shows its icon only while every
    /// action has room for its icon and whole title.
    package override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        let count = CGFloat(buttons.count)
        let each = (bounds.width / count * 2).rounded(.down) / 2
        let equal = each >= equalActionWidth - 0.5
        let tight = tightWidths
        let tightTotal = max(tight.reduce(0, +), 1)
        let icons = equal && each >= naturalActionWidth - 0.5
        var x = bounds.minX
        for (index, button) in buttons.enumerated() {
            let width = equal ? each : (tight[index] * bounds.width / tightTotal * 2).rounded(.down) / 2
            let next = index == buttons.count - 1 ? bounds.maxX : x + width
            button.frame = CGRect(x: x, y: bounds.minY, width: next - x, height: bounds.height)
            (button as? SwipeActionButton)?.showsIcon = icons
            x = next
        }
    }

    /// Dispatches both native clicks and accessibility presses through the same command.
    @objc private func pressed(_ button: NSButton) {
        guard actions.indices.contains(button.tag), button.isEnabled else { return }
        actions[button.tag].perform()
    }
}

/// One swipe action: a native button (its press, its accessibility, its title read out) that draws its own area: the
/// fill, then its icon and title as one group centred across the area, the title's capitals on the area's middle and
/// the icon's middle there too, the title cut at its tail where the area is too narrow. Darkened while pressed.
package final class SwipeActionButton: NSButton {
    /// The area's colour.
    private let fill: NSColor
    /// The title's and icon's colour.
    private let ink: NSColor
    /// The icon, if the action has one.
    private let icon: NSImage?
    /// The title's font.
    private let titleFont: NSFont
    /// The text system's line measures: where a line drawn from the top of its rectangle puts its baseline.
    private static let layout = NSLayoutManager()
    /// Whether the icon is drawn (the strip drops every icon at once when it is narrow).
    package internal(set) var showsIcon = true {
        didSet {
            if showsIcon != oldValue {
                needsDisplay = true
            }
        }
    }

    /// A button for `action`, its title in `font`.
    init(action: RowSwipeActionsView.Action, font: NSFont) {
        fill = action.fill
        ink = action.ink
        icon = action.image
        reachesOthers = action.reachesOthers
        titleFont = font
        super.init(frame: .zero)
        isBordered = false
        title = action.title
        attributedTitle = NSAttributedString(string: action.title, attributes: [.font: font, .foregroundColor: action.ink])
        setButtonType(.momentaryChange)
        setAccessibilityLabel(action.title)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Whether others see what the action does.
    private let reachesOthers: Bool

    /// Drawn from the top.
    override package var isFlipped: Bool { true }

    /// A private action (alerts, read state) acts on a first click from another app; one others see (Leave) only brings
    /// the window forward (rule 3).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !reachesOthers
    }

    /// The title's whole width.
    var titleWidth: CGFloat {
        ceil(attributedTitle.size().width)
    }

    /// The icon's room, with the gap after it.
    private var iconRoom: CGFloat {
        guard showsIcon, let icon else { return 0 }
        return icon.size.width + RowSwipeActionsView.iconGap
    }

    /// The width with padding, icon and whole title.
    var naturalWidth: CGFloat {
        2 * RowSwipeActionsView.padding + (icon.map { $0.size.width + RowSwipeActionsView.iconGap } ?? 0) + titleWidth
    }

    /// The fill, then the icon and title centred as one group.
    override package func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
        if isHighlighted {
            NSColor.black.withAlphaComponent(0.18).setFill()
            bounds.fill(using: .sourceAtop)
        }
        let room = max(bounds.width - 2 * RowSwipeActionsView.tightPadding - iconRoom, 0)
        let shownTitle = min(titleWidth, room)
        let group = iconRoom + shownTitle
        let start = ((bounds.midX - group / 2) * 2).rounded() / 2
        if showsIcon, let icon {
            let size = icon.size
            let rect = CGRect(x: start, y: ((bounds.midY - size.height / 2) * 2).rounded() / 2, width: size.width, height: size.height)
            draw(icon, in: rect)
        }
        let baseline = ((bounds.midY + titleFont.capHeight / 2) * 2).rounded() / 2
        let ascent = Self.layout.defaultBaselineOffset(for: titleFont)
        let line = CGRect(x: start + iconRoom, y: baseline - ascent, width: shownTitle, height: Self.layout.defaultLineHeight(for: titleFont))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(attributedString: attributedTitle)
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        text.draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Draws `image` in `rect`, a template image in the title's colour.
    private func draw(_ image: NSImage, in rect: CGRect) {
        guard image.isTemplate, let context = NSGraphicsContext.current?.cgContext else {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        context.saveGState()
        context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        ink.setFill()
        rect.fill(using: .sourceAtop)
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
