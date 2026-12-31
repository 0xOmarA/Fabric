package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout

/// Choosing the first conversation is explicit. Show names and counts already
/// available in Home, without loading message bodies or opening a timeline.
package final class CatchUpView: FlippedProgrammaticView {
    fileprivate struct Choice: Equatable {
        let room: RoomId
        let title: String
        let detail: String
        let peer: UserId?
        let photo: MxcUri?
        let symbol: SymbolName
        let mention: Bool
    }

    /// Keep the shortcuts in place for this visit. Names and counts still
    /// update, and a read or muted conversation gives its place to another.
    private static func choices(in items: [RoomListItem], keeping previous: [RoomId], locale: Locale) -> [Choice] {
        var retained: [RoomId: Choice] = [:]
        var mentions: [Choice] = [], direct: [Choice] = [], other: [Choice] = []
        for item in items where item.standing == .member && item.alerts == .shown && !item.lowPriority && !item.ownConversation {
            let stays = previous.contains(item.id)
            var mention = false
            let detail: String
            switch item.badge {
            case .highlight(let count):
                if !stays && mentions.count == 5 { continue }
                detail = RoomListText.mentionCount(count)
                mention = true
            case .notify, .quiet:
                if !stays && (item.directness == .direct ? direct : other).count == 5 { continue }
                detail = item.badge == .quiet ? L10n.a11yUnreadQuiet() : L10n.a11yUnreadCount(count: RoomListText.badge(item.badge, locale: locale))
            case .none, .notCounted, .markedUnread: continue
            }
            let title = RoomListText.title(item.title, locale: locale) + (RoomListText.suffix(of: item).map { "  " + $0 } ?? "")
            let choice = Choice(room: item.id, title: title, detail: detail, peer: item.directPeer, photo: item.personAvatar,
                                symbol: item.access.sidebarSymbol, mention: mention)
            if stays { retained[item.id] = choice }
            else if mention { mentions.append(choice) }
            else if item.directness == .direct { direct.append(choice) }
            else { other.append(choice) }
        }
        let priority = previous.compactMap { retained[$0] } + mentions + direct
        return Array((priority.isEmpty ? other : priority).prefix(5))
    }

    private let heading = NSTextField(labelWithString: L10n.emptyPaneCatchUp())
    private let suggestions = NSTextField(labelWithString: "")
    package let summary = NSTextField(labelWithString: "")
    package let browse = ContentButton(title: L10n.emptyPaneViewUnreads(), style: .outlined)
    package var conversations: [NSButton] { buttons }
    private var buttons: [ConversationButton] = []
    package var open: (RoomId?) -> Void = { _ in }

    package init() {
        super.init(frame: .zero)
        heading.font = FabricFont.font(.fullPageHeadline)
        heading.textColor = FabricColor.color(.nameText)
        heading.setVoiceOverRole(.headingRole)
        summary.font = FabricFont.font(.fullPageBody)
        summary.textColor = FabricColor.color(.metaText)
        summary.lineBreakMode = .byTruncatingTail
        addSubview(heading)
        addSubview(summary)
        browse.setVoiceOverLabel(L10n.emptyPaneViewUnreadsLabel())
        browse.target = self
        browse.action = #selector(choose(_:))
        browse.activatesFocusedReturn = true
        addSubview(browse)
        suggestions.font = FabricFont.font(.listSection)
        suggestions.textColor = FabricColor.color(.metaText)
        suggestions.setVoiceOverRole(.headingRole)
        addSubview(suggestions)
    }

    package func show(count: Int, items: [RoomListItem], scope: ListScopeTitle, locale: Locale, avatars: any RoomAvatarImages) {
        let choices = Self.choices(in: items, keeping: buttons.map(\.room), locale: locale)
        summary.stringValue = L10n.emptyPaneUnreadMany(count: count)
        suggestions.stringValue = scope == .directMessages ? L10n.emptyPaneUnreadDMs() : L10n.emptyPaneSuggestions()
        let next = choices.map { choice -> ConversationButton in
            if let row = buttons.first(where: { $0.room == choice.room }) {
                row.show(choice, avatars: avatars)
                return row
            }
            let row = ConversationButton(choice, avatars: avatars)
            row.target = self
            row.action = #selector(choose(_:))
            addSubview(row)
            return row
        }
        for button in buttons where !next.contains(button) { button.removeFromSuperview() }
        buttons = next
        needsLayout = true
    }

    @objc private func choose(_ sender: NSButton) {
        if sender === browse { open(nil) }
        else if let button = sender as? ConversationButton, buttons.contains(button), !button.isHidden { open(button.room) }
    }

    /// The old card can cover the incoming list until its first rows are ready.
    override package func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        dirtyRect.fill()
    }

    package override func layout() {
        super.layout()
        let width = min(430, max(0, bounds.width - 48))
        let x = floor((bounds.width - width) / 2)
        let labelWidth = max(0, width - 20)
        // The account total and its action stay together, above the local shortcuts.
        // An incoming DM must never put an Open Conversation target under that click.
        let linkWidth = min(labelWidth, ceil(browse.intrinsicContentSize.width))
        let stacked = labelWidth < linkWidth + 318
        let top = max(0, floor((bounds.height - 100) * 0.36))
        let textWidth = stacked ? labelWidth : labelWidth - linkWidth - 18
        heading.frame = CGRect(x: x + 10, y: top, width: textWidth, height: 29)
        summary.frame = CGRect(x: x + 10, y: top + 32, width: textWidth, height: 21)
        browse.frame = CGRect(x: stacked ? x + 10 : x + width - 10 - linkWidth, y: top + (stacked ? 66 : 13), width: linkWidth, height: 28)
        LayoutMirror(self).apply(to: [heading, summary, browse])

        let start = top + (stacked ? 120 : 82)
        let step: CGFloat = 46
        let shown = min(buttons.count, max(0, Int((bounds.height - start - 40) / step)))
        suggestions.isHidden = shown == 0
        suggestions.frame = CGRect(x: x + 10, y: start, width: labelWidth, height: 21)
        for (index, button) in buttons.enumerated() {
            button.isHidden = index >= shown
            guard !button.isHidden else { continue }
            button.frame = CGRect(x: x, y: start + 28 + CGFloat(index) * step, width: width, height: step)
        }
    }
}

private final class ConversationButton: KeyStopButton, PointerHoverable {
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let avatar = AvatarView(side: 26, surface: .card)
    private let glyph = NSImageView()
    private let pointer = PointerHover()
    let room: RoomId

    init(_ choice: CatchUpView.Choice, avatars: any RoomAvatarImages) {
        room = choice.room
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        activatesFocusedReturn = true
        glyph.contentTintColor = FabricColor.color(.metaText)
        name.font = FabricFont.font(.listSection)
        name.textColor = FabricColor.color(.nameText)
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = FabricFont.font(.fullPageBody)
        for part in [avatar, glyph, name, detail] as [NSView] {
            part.setAccessibilityElement(false)
            addSubview(part)
        }
        show(choice, avatars: avatars)
        pointer.install(on: self)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ choice: CatchUpView.Choice, avatars: any RoomAvatarImages) {
        title = choice.title
        name.stringValue = choice.title
        detail.stringValue = choice.detail
        detail.textColor = choice.mention ? FabricColor.color(.link) : FabricColor.color(.metaText)
        avatar.isHidden = choice.peer == nil
        glyph.isHidden = !avatar.isHidden
        if let peer = choice.peer { avatar.show(.defaultAvatar(userID: peer), photo: choice.photo, from: avatars) }
        else { glyph.image = FabricSymbol.image(SymbolUse(choice.symbol, 17, .medium)) }
        setAccessibilityLabel(choice.title + ", " + choice.detail)
        toolTip = RoomListText.helpTag(peer: choice.peer, truncated: choice.title)
        needsLayout = true
    }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 125 || event.keyCode == 126, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let rows = (target as? CatchUpView)?.conversations, let index = rows.firstIndex(of: self) else {
            super.keyDown(with: event)
            return
        }
        let next = index + (event.keyCode == 125 ? 1 : -1)
        if rows.indices.contains(next), !rows[next].isHidden { FormKit.window(of: self)?.makeFirstResponder(rows[next]) }
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    func pointerHoverChanged(_ hovered: Bool) { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let focus = FormKit.window(of: self)?.firstResponder === self
        guard isHighlighted || pointer.isHovered || focus else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        FabricColor.color(isHighlighted ? .rowPressed : .rowHover).setFill()
        path.fill()
        if focus {
            FabricColor.color(.focusRing).setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }

    override func layout() {
        super.layout()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let right = min(ceil(detail.intrinsicContentSize.width) + 4, floor(bounds.width * 0.4))
        avatar.frame = CGRect(x: rtl ? bounds.width - 38 : 12, y: bounds.midY - 13, width: 26, height: 26)
        glyph.frame = avatar.frame
        name.frame = CGRect(x: rtl ? 22 + right : 47, y: bounds.midY - 10, width: max(0, bounds.width - right - 69), height: 20)
        detail.frame = CGRect(x: rtl ? 10 : bounds.width - 10 - right, y: bounds.midY - 9, width: right, height: 18)
    }
}
