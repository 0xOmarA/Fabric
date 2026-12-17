package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricAccount
internal import FabricAPI
internal import FabricPresentation
internal import FabricRuntime
internal import FabricTextLayout

/// What one room row of the space browser shows (3.16.1).
@MainActor
package struct RoomRowContent {
    /// The room's ID, which colours its monogram.
    package let id: String
    /// The name.
    package let name: String
    /// The join-rule glyph.
    package let glyph: SymbolName
    /// The joined member count.
    package let memberCount: Int
    /// The topic, when it has one.
    package let topic: String?
    package let joined: Bool
    /// The caption of line 3, when the outcome has one.
    package let caption: String?
    /// Whether the caption describes a room action's refusal.
    package let showsRefusal: Bool
    /// The trailing buttons and indicators, leading to trailing.
    package let trailing: [NSView]
    /// The trailing buttons that turn green while the row is hovered: the outcome's Join, Ask to Join or Ask Again.
    package let litWithRow: [FormButton]
    /// The picture, as the sidebar draws the conversation (a direct conversation its person); the room's monogram when nil.
    package let picture: AvatarContent?
    /// The photo the picture shows once it arrives.
    package let photo: MxcUri?
    /// Where the photo comes from.
    package let avatars: (any RoomAvatarImages)?

    /// Content of its parts.
    package init(
        id: String, name: String, glyph: SymbolName, memberCount: Int, topic: String?, joined: Bool, caption: String?, trailing: [NSView],
        litWithRow: [FormButton] = [], showsRefusal: Bool = false, picture: AvatarContent? = nil, photo: MxcUri? = nil,
        avatars: (any RoomAvatarImages)? = nil
    ) {
        self.picture = picture
        self.photo = photo
        self.avatars = avatars
        self.id = id
        self.name = name
        self.glyph = glyph
        self.memberCount = memberCount
        self.topic = topic
        self.joined = joined
        self.caption = caption
        self.showsRefusal = showsRefusal
        self.trailing = trailing
        self.litWithRow = litWithRow
    }
}

/// One room row (3.16.1): a 36 pt rounded-square avatar, the join-rule glyph and the name in 14 pt Bold, a 13 pt
/// `metaText` line with Joined, the member count and the topic, a 12.5 pt caption line when the outcome has one, and
/// the buttons at the trailing end. While its page's hover (`RoomRowsHover`) puts the pointer on it, it fills
/// `rowHover` and its outcome button (Join, Ask to Join, Ask Again) turns green. 64 pt, 82 pt with a caption. A click
/// on the row itself does what Return does (3.16.1: an unjoined row's click is View, a joined row's opens it) and shows
/// the hand where it does something; a row whose click only takes focus keeps the arrow.
package final class RoomRowView: FormSurfaceView, RoomRowsHoverable {
    /// The titles of the row's trailing buttons, leading first (tests and diagnostics).
    package let trailingTitles: [String]
    /// The trailing buttons VoiceOver offers as the row's actions.
    private let actionButtons: [NSButton]
    /// The trailing controls, which take their own clicks.
    private let controls: [NSView]
    /// What the page's hover knows the row by: its room.
    package let hoverElement: RoomRowsHover.Element
    /// The buttons that turn green while the row is hovered or holds keyboard focus.
    package let litWithRow: [FormButton]
    /// Whether the row shows its hover.
    package private(set) var isHovered = false
    /// What Return and VoiceOver's press on the row do: what a click on the row itself does in 3.16.1, opening a joined
    /// room or showing a world-readable room's preview; nil where the row only takes focus. Never Join or Ask to Join:
    /// those are the row's buttons', which the person reaches with Tab and presses, so nothing another person sees
    /// starts from Return on a row.
    package var onActivate: (() -> Void)? {
        didSet { FormKit.window(of: self)?.invalidateCursorRects(for: self) }
    }
    /// ↑ and ↓ on the row: the page moves keyboard focus and answers whether it did.
    package var onStep: ((RowStep) -> Bool)?
    /// The 2 pt `focusRing` ring, inset 2 pt with a 6 pt radius, shown while the row holds keyboard focus (3.16.6).
    package let focusRing = KeyFocusRingView(radius: 6)
    /// Whether the row holds keyboard focus.
    package private(set) var hasKeyFocus = false
    /// The conversation's name as the row shows it.
    package private(set) var title = ""
    package private(set) var room = ""
    private var titleLabel = NSTextField()
    /// The line under the name: Joined, the member count and the description.
    private var metaLabel = NSTextField()
    package private(set) var picture = AvatarContent.personNotKnown

    /// The words of the line under the name, as drawn ("✓ Joined · 45 members · …").
    package var metaText: String {
        metaLabel.stringValue
    }

    /// How the line under the name ends where it does not fit, as it is drawn: by the paragraph style of its text.
    package var metaLineEnding: NSLineBreakMode? {
        let text = metaLabel.attributedStringValue
        guard text.length > 0 else { return nil }
        let last = NSRange(location: text.length - 1, length: 1)
        return (text.rulerAttributes(in: last)[.paragraphStyle] as? NSParagraphStyle)?.lineBreakMode
    }

    /// Whether the row draws its join-rule glyph; a direct conversation's row does not.
    package private(set) var showsGlyph = true

    /// Whether `picture` shows a person, as a direct conversation's does.
    static func isDirect(_ picture: AvatarContent?) -> Bool {
        switch picture {
        case .defaultAvatar, .personNotKnown: true
        case .photo, .roomMonogram, nil: false
        }
    }

    /// `text` cut at the end with an ellipsis where it does not fit: an attributed string's own paragraph style decides
    /// how its line ends, so the field's line-break mode alone leaves it clipped mid-letter.
    static func cutAtTheEnd(_ text: NSAttributedString) -> NSAttributedString {
        let cut = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        cut.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cut.length))
        return cut
    }

    /// `text` on one line: its line breaks and runs of white space each one space.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// How far below the row's top its name's label begins, laid out.
    package var titleInset: CGFloat {
        titleLabel.convert(titleLabel.bounds, to: self).minY.rounded()
    }

    /// How many lines the line under the name takes, laid out.
    package var metaLineCount: Int {
        let line = NSLayoutManager().defaultLineHeight(for: metaLabel.font ?? FormKit.metaFont)
        return max(1, Int((metaLabel.frame.height / line).rounded()))
    }

    package init(_ content: RoomRowContent) {
        trailingTitles = content.trailing.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }
        actionButtons = content.trailing.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty }
        controls = content.trailing.filter { $0 is NSControl }
        hoverElement = .room(content.id)
        litWithRow = content.litWithRow
        super.init(fill: nil, edge: nil, radius: 0)
        let glyph = FormKit.symbol(content.glyph, size: DirectoryRoomRowLayout.joinGlyphSize, weight: .semibold, ink: .metaText)
        glyph.hideFromVoiceOver()
        // A conversation pictured by a person is a direct one: the sidebar draws it with no join-rule glyph, and so does
        // this row (the owner's report of 2026-11-24).
        let direct = Self.isDirect(content.picture)
        glyph.isHidden = direct
        showsGlyph = !direct
        let title = FormKit.label(content.name, font: FabricFont.font(size: DirectoryRoomRowLayout.titleSize, weight: .bold, design: .standard), ink: .bodyText)
        self.title = content.name
        room = content.id
        titleLabel = title
        let line1 = FormKit.row([glyph, title], spacing: DirectoryRoomRowLayout.titleGap)
        var parts: [(String, NSFont, ColourRole)] = []
        let meta = FormKit.metaFont
        if content.joined {
            parts.append(("\u{2713} ", meta, .primaryGreen))
            parts.append(("\(FormsCopy.joined) \u{00B7} ", meta, .metaText))
        }
        parts.append((FormsCopy.members(content.memberCount), meta, .metaText))
        // The description is plain words on this one line, its line breaks spaces, cut at the row's end: a link in it is
        // not laid out as a link and never wraps; the whole description is the row's help tag and VoiceOver text (the
        // owner's report of 2026-11-24).
        let topic = content.topic.map(Self.oneLine)
        if let topic, !topic.isEmpty {
            parts.append((" \u{00B7} \(topic)", meta, .metaText))
        }
        let line2 = FormKit.label(parts: parts)
        line2.usesSingleLineMode = true
        line2.cell?.wraps = false
        line2.lineBreakMode = .byTruncatingTail
        line2.maximumNumberOfLines = 1
        line2.attributedStringValue = Self.cutAtTheEnd(line2.attributedStringValue)
        line2.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel = line2
        toolTip = content.topic.flatMap { $0.isEmpty ? nil : $0 }
        var lines: [NSView] = [line1, line2]
        if let caption = content.caption {
            let font = FabricFont.font(size: DirectoryRoomRowLayout.captionSize, weight: .regular, design: .standard)
            let label = FormKit.label(caption, font: font, ink: .metaText)
            if content.showsRefusal {
                let notice = NSStackView()
                let mark = FormKit.symbol(.exclamationmarkTriangle, size: FormFeedbackStyle.refusalMarkSide, ink: .metaText)
                FormFeedbackStyle.refusal.install(in: notice, mark: mark, words: label, action: nil)
                lines.append(notice)
            } else {
                lines.append(label)
            }
        }
        let text = FormKit.column(lines, spacing: DirectoryRoomRowLayout.lineGap)
        let avatar = AvatarView(side: DirectoryRoomRowLayout.portraitSide, surface: .card)
        let shown = content.picture ?? .roomMonogram(roomID: content.id, name: content.name)
        picture = shown
        avatar.show(shown, photo: content.photo, from: content.avatars)
        let end = FormKit.row(content.trailing, spacing: DirectoryRoomRowLayout.actionGap)
        DirectoryRoomRowLayout.install(in: self, portrait: avatar, text: text, actions: end, hasCaption: content.caption != nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        let kind = direct ? nil : content.glyph == .number ? "public room" : "private room"
        // A joined room says so as the row draws it ("✓ Joined"), after its name and kind (N28M-9).
        let joined = content.joined ? FormsCopy.joined : nil
        setAccessibilityLabel(([content.name, kind, joined, FormsCopy.members(content.memberCount)].compactMap { $0 } + [content.topic, content.caption].compactMap { $0 }).joined(separator: ", "))
        addSubview(focusRing)
    }

    /// The row's buttons as its actions (3.16.6), each as its press does, only while enabled. Answered through the
    /// getter, which is what an outside client (VoiceOver) asks: a list set on the row never reached one (lint L44).
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        actionButtons.map { button in
            NSAccessibilityCustomAction(name: button.title) { [weak button] in
                guard let button, button.isEnabled else {
                    return false
                }
                button.performClick(nil)
                return true
            }
        }
    }

    /// Places the ring 2 pt inside the row.
    override package func layout() {
        super.layout()
        focusRing.frame = bounds.insetBy(dx: 2, dy: 2)
    }

    /// The row is a keyboard stop (3.16.6): Tab and ↑ ↓ reach it, and a click on it moves keyboard focus to it.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// A point on the row's avatar, name or lines is the row's own; its buttons keep their clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return controls.contains { hit === $0 || hit.isDescendant(of: $0) } ? hit : self
    }

    /// A click on the row's body, away from its buttons (which take their own clicks), moves keyboard focus to it.
    override package func mouseDown(with event: NSEvent) {
        FormKit.window(of: self)?.makeFirstResponder(self)
    }

    /// The click ends inside the row: it does what Return does (3.16.1); a release outside the row does nothing.
    override package func mouseUp(with event: NSEvent) {
        guard let onActivate, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        onActivate()
    }

    /// The hand over a row whose click opens something.
    override package func resetCursorRects() {
        if onActivate != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    /// Keyboard focus arrived: the ring shows and the outcome button turns green, as under the pointer.
    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showKeyFocus(true)
        }
        return accepted
    }

    /// Keyboard focus left: the ring goes, and the button is green only while the pointer is on the row.
    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            showKeyFocus(false)
        }
        return accepted
    }

    /// ↑ and ↓ move between rows; Return and Enter do what a click on the row does, and nothing on a row whose click
    /// only takes focus (they never reach a button of the row or the window).
    override package func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            switch event.specialKey {
            case .upArrow?:
                if onStep?(.up) == true {
                    return
                }
            case .downArrow?:
                if onStep?(.down) == true {
                    return
                }
            case .carriageReturn?, .enter?:
                // Only the row's own Return: one a focused button of the row passed up does not open or View.
                if FormKit.window(of: self)?.firstResponder === self {
                    onActivate?()
                }
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    /// VoiceOver's press does what Return does.
    override package func accessibilityPerformPress() -> Bool {
        guard let onActivate else {
            return false
        }
        onActivate()
        return true
    }

    /// Shows or drops the keyboard focus look.
    private func showKeyFocus(_ on: Bool) {
        hasKeyFocus = on
        focusRing.isHidden = !on
        litWithRow.forEach { $0.litByRow = on || isHovered }
    }

    /// Fills the row `rowHover` and turns its outcome button green, or drops both.
    package func showHover(_ on: Bool) {
        guard on != isHovered else {
            return
        }
        isHovered = on
        HoverWork.lookChanges += 1
        fill = on ? .rowHover : nil
        litWithRow.forEach { $0.litByRow = on || hasKeyFocus }
    }
}

/// Supplies the loading row for the space browser.
@MainActor func makeDirectoryLoadingRow() -> SkeletonPlaceholderRow {
    SkeletonPlaceholderRow(.directoryRoom) { appearance in
        FabricColor.resolved(.skeleton, in: DesignAppearance(appearance)).color
    }
}

/// A full-width 1 pt `hairline`.
package final class HairlineView: FormSurfaceView {
    package init() {
        super.init(fill: .hairline, edge: nil, radius: 0)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
}

/// The shared row focus outline in Fabric's appearance role.
package final class KeyFocusRingView: FormFocusOutlineView {
    /// A hidden ring whose palette follows the directory's current appearance.
    package init(radius: CGFloat) {
        super.init(radius: radius) { native in
            FabricColor.resolved(.focusRing, in: DesignAppearance(native)).color
        }
    }
}

/// Keeps keyboard focus on a room's row across a redraw: a page draws its rows anew when its model's state changes (a
/// join under way, a page of results, the account's standing read), so the row, or the row's button, that held focus
/// before hands it to the same room's new row after (3.16.6: the keyboard user keeps their place).
@MainActor
package struct RoomRowsKeyFocus {
    /// The room whose row (or one of whose buttons) held focus; nil when none did.
    private let room: RoomRowsHover.Element?
    private let window: NSWindow?

    /// What holds focus among `rows` of the page `view`, before the redraw.
    package init(holder rows: [RoomRowView], in view: NSView) {
        let window = FormKit.window(of: view)
        self.window = window
        let responder = window?.firstResponder as? NSView
        room = rows.first { row in responder.map { $0 === row || $0.isDescendant(of: row) } ?? false }?.hoverElement
    }

    /// Puts focus on the new row of the same room, when one held it before and the room is still listed.
    package func restore(on rows: [RoomRowView]) {
        guard let room, let row = rows.first(where: { $0.hoverElement == room }) else {
            return
        }
        window?.makeFirstResponder(row)
    }
}

/// A view of a page of room rows that its page's hover lights: a room row or a space browser's group header.
@MainActor
package protocol RoomRowsHoverable: HoverLook {
    /// What the page's hover knows the view by.
    var hoverElement: RoomRowsHover.Element { get }
}

/// The hover of the space browser: one `HoverTracker` over the
/// page's scroll view, never a tracking area per row. On every move, exit, scroll and relayout it decides which one row
/// or group header is under the pointer where a click there would reach the page (none under a card, a popover or the
/// band lying over it), and only that one shows its hover: a row its `rowHover` and its Join or Ask to Join green, a
/// group header its pill. A redraw of the rows forgets the hover, and the next layout lights the row then under the
/// pointer.
@MainActor
package final class RoomRowsHover {
    /// What a page's hover can be on.
    package enum Element: Hashable, Sendable {
        /// The row of the room of this ID.
        case room(String)
        /// The group header of the space of this name (the space browser's).
        case group(String)
    }

    package let tracker: HoverTracker<Element>
    /// The page's scroll view, the container.
    private weak var scroll: NSScrollView?
    /// The views the rows' draw last made, by element.
    private var views: [Element: any RoomRowsHoverable] = [:]
    /// Follows the scroll view's clip view scrolling.
    private var scrollObservation: NotificationObservation?

    /// The hover of the space browser; its trace counts lines on the system's clock, which only paces the log.
    package init() {
        tracker = HoverTracker(container: .spaceBrowser, clock: TimeSourceInstantClock(.system))
        tracker.element = { [weak self] point in self?.element(at: point) }
        tracker.elementKind = { element in
            switch element {
            case .room: .row
            case .group: .header
            case nil: .none
            }
        }
        tracker.changed = { [weak self] old, new in
            guard let self else {
                return
            }
            if let old {
                self.views[old]?.showHover(false)
            }
            if let new {
                self.views[new]?.showHover(true)
            }
        }
    }

    /// The view the hover is on now, nil when none.
    package var hovered: (any RoomRowsHoverable)? {
        tracker.current.flatMap { views[$0] }
    }

    /// Follows `scroll`, the page's scroll view: its scrolling decides the hover again.
    func follow(_ scroll: NSScrollView) {
        self.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.tracker.recompute(.scroll)
        }
    }

    /// The rows were drawn again as `views`: the old ones' hover is forgotten (they left the page), and the layout that
    /// follows lights the one under the pointer.
    func show(_ views: [any RoomRowsHoverable]) {
        tracker.forget()
        self.views = Dictionary(views.map { ($0.hoverElement, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The page laid out: the tracking area follows the scroll view and the hover is decided again.
    func laidOut() {
        if let scroll {
            tracker.install(on: scroll)
        }
        tracker.recompute(.layout)
    }

    /// The row or group header under `point` (window coordinates): where the window's hit test lands inside the scroll
    /// view, the drawn view holding what it hits; nil where it lands on anything else.
    private func element(at point: CGPoint) -> Element? {
        guard let scroll else {
            return nil
        }
        switch scroll.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: scroll) else {
                return nil
            }
            return views.first { hit.isDescendant(of: $0.value) }?.key
        case .nothing:
            return nil
        case .outsideWindow:
            return views.first { $0.value.convert($0.value.bounds, to: nil).contains(point) }?.key
        }
    }
}
