package import AppKit
internal import FabricStrings

/// The menu wrapper of DESIGN.md C65: system `NSMenu`s everywhere; the system draws the glass and Fabric sets no
/// background. Leading symbols (13.5 pt) show only in the message menu and the channel header's ⋯ menu; destructive
/// items come last, in `destructive`; section headers are text, not controls.
@MainActor
package enum FabricMenu {
    /// Which menu is being built, which decides whether item images show (2.8 rendering rules).
    package enum Kind: Sendable, Hashable, CaseIterable {
        /// The message menu [C65]: symbols shown.
        case message
        /// The channel header's ⋯ menu [C35]: symbols shown.
        case headerMore
        /// The composer's Add menu (3.11): symbols shown.
        case composerAdd
        /// The rail's + menu (3.3.4): symbols shown.
        case railCreate
        /// Every other menu: the macOS 27 default, images hidden.
        case other

        /// Whether the menu shows its items' images.
        package var showsImages: Bool {
            self != .other
        }
    }

    /// One item of a menu built here.
    package struct Item {
        /// The title, title case, with "…" when the item asks for more.
        package let title: String
        /// The leading symbol, shown only where the menu kind shows images.
        package let symbol: SymbolName?
        /// The key equivalent.
        package let key: String
        /// The modifiers of the key equivalent.
        package let modifiers: NSEvent.ModifierFlags
        /// Whether the item destroys something (`destructive`, and last in its menu).
        package let isDestructive: Bool
        /// The action.
        package let action: Selector?
        /// The target, nil for the responder chain.
        package weak var target: AnyObject?

        /// An item.
        package init(
            title: String, symbol: SymbolName? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command, isDestructive: Bool = false,
            action: Selector?, target: AnyObject? = nil
        ) {
            self.title = title
            self.symbol = symbol
            self.key = key
            self.modifiers = modifiers
            self.isDestructive = isDestructive
            self.action = action
            self.target = target
        }
    }

    /// One group of a menu: an optional section header, then items; groups are separated.
    package struct Group {
        /// The section header's text, if any.
        package let header: String?
        /// The items.
        package let items: [Item]

        /// A group.
        package init(header: String? = nil, items: [Item]) {
            self.header = header
            self.items = items
        }
    }

    /// The menu of `groups`, the destructive items moved to a last group of their own (`destructiveItemsAreLastAndRed`).
    package static func menu(_ kind: Kind, groups: [Group]) -> NSMenu {
        let menu = NSMenu()
        let plain = groups.map { Group(header: $0.header, items: $0.items.filter { !$0.isDestructive }) }.filter { !$0.items.isEmpty || $0.header != nil }
        let destructive = groups.flatMap(\.items).filter(\.isDestructive)
        let all = destructive.isEmpty ? plain : plain + [Group(items: destructive)]
        for (index, group) in all.enumerated() {
            if index > 0 {
                menu.addItem(.separator())
            }
            if let header = group.header {
                menu.addItem(.sectionHeader(title: header))
            }
            for item in group.items {
                menu.addItem(menuItem(item, kind: kind))
            }
        }
        return menu
    }

    /// One `NSMenuItem`.
    private static func menuItem(_ item: Item, kind: Kind) -> NSMenuItem {
        let menuItem = NSMenuItem(title: item.title, action: item.action, keyEquivalent: item.key)
        menuItem.keyEquivalentModifierMask = item.key.isEmpty ? [] : item.modifiers
        menuItem.target = item.target
        if let symbol = item.symbol {
            menuItem.image = FabricSymbol.image(SymbolUse(symbol, 13.5))
        }
        if #available(macOS 27.0, *) {
            menuItem.preferredImageVisibility = kind.showsImages ? .visible : .automatic
        }
        if item.isDestructive {
            menuItem.attributedTitle = NSAttributedString(
                string: item.title, attributes: [.foregroundColor: FabricColor.color(.destructive), .font: NSFont.menuFont(ofSize: 0)])
        }
        return menuItem
    }
}

/// A sheet's header (C67): 24 pt padding, the title in 22 pt Bold leading, a 20 pt plain `xmark` cell at the top
/// trailing corner that cancels as Escape does, and an optional body in 13 pt `metaText`.
package final class SheetHeaderView: NSView {
    /// The title.
    package let titleLabel: NSTextField
    /// The body under it.
    package let bodyLabel: NSTextField?
    /// The close cell.
    package let close: ContentButton

    /// A header with `title`, an optional `body`, and a close cell labelled `closeLabel` that sends `cancelOperation:`.
    package init(title: String, body: String?, closeLabel: String, appearance: DesignAppearance) {
        titleLabel = stateLabel(title, role: .sheetTitle, colour: .fixed(.bodyText), appearance: appearance, lines: 2, alignment: .natural)
        titleLabel.setVoiceOverHeading()
        bodyLabel = body.map { stateLabel($0, role: .sheetBody, colour: .fixed(.metaText), appearance: appearance, alignment: .natural) }
        close = ContentButton(symbol: SymbolUse(.xmark, 12.5, .semibold), label: closeLabel)
        close.contrast = ContrastSetting(appearance)
        close.action = #selector(NSResponder.cancelOperation(_:))
        close.keyEquivalent = "\u{1b}"
        super.init(frame: CGRect(x: 0, y: 0, width: 520, height: 80))
        for view in [titleLabel, close] + [bodyLabel].compactMap({ $0 }) {
            addSubview(view)
        }
        needsLayout = true
    }

    /// Headers are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Lays out the title, the close cell and the body inside the 24 pt padding.
    override package func layout() {
        super.layout()
        let padding = FabricMetric[.sheetPadding]
        let width = bounds.width - 2 * padding - 28
        let titleSize = titleLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        titleLabel.frame = CGRect(x: padding, y: padding, width: width, height: titleSize.height.rounded(.up))
        close.frame = CGRect(x: bounds.width - padding - 20, y: padding + 2, width: 20, height: 20)
        if let bodyLabel {
            let size = bodyLabel.sizeThatFits(CGSize(width: bounds.width - 2 * padding, height: .greatestFiniteMagnitude))
            bodyLabel.frame = CGRect(x: padding, y: titleLabel.frame.maxY + 8, width: bounds.width - 2 * padding, height: size.height.rounded(.up))
        }
    }

    /// The header's height after layout.
    package var contentHeight: CGFloat {
        (bodyLabel?.frame.maxY ?? titleLabel.frame.maxY)
    }
}

/// Text tabs inside a sheet (C67, as the channel header's tab row draws them): 13 pt Semibold, `metaText` and the
/// selected tab `bodyText` with a 2 pt `tabUnderline` under it; a tab group for accessibility, each tab a radio
/// button, ← → moving between them.
package final class SheetTabsView: NSView {
    /// The tabs, in order.
    package let tabs: [NSButton]
    /// The selected tab's index.
    package private(set) var selectedIndex: Int
    /// The underline.
    private let underline = CALayer()
    /// The window's key state (the underline takes `tabUnderlineNotKey` while it is not key).
    package var keyState: WindowKeyState = .key {
        didSet { needsLayout = true }
    }
    /// The display options' contrast: the titles and both underlines take their increased-contrast values under
    /// Increase Contrast (2.6.7, 2.9.9).
    package let contrast: ContrastSetting

    /// Tabs titled `titles`, the first selected.
    package init(titles: [String], selected: Int = 0, contrast: ContrastSetting = .standard) {
        selectedIndex = selected
        self.contrast = contrast
        tabs = titles.map { NSButton(title: $0, target: nil, action: nil) }
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 34))
        wantsLayer = true
        for (index, tab) in tabs.enumerated() {
            tab.isBordered = false
            tab.setButtonType(.radio)
            tab.imagePosition = .noImage
            tab.tag = index
            tab.target = self
            tab.action = #selector(choose(_:))
            tab.setVoiceOverRole(.radioButton)
            addSubview(tab)
        }
        layer?.addSublayer(underline)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
    }

    /// Tabs are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Selects the clicked tab.
    @objc private func choose(_ sender: NSButton) {
        select(sender.tag)
    }

    /// Selects tab `index`.
    package func select(_ index: Int) {
        guard tabs.indices.contains(index) else {
            return
        }
        selectedIndex = index
        needsLayout = true
    }

    /// ← and → move between tabs.
    override package func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .some(.leftArrow): select(selectedIndex - 1)
        case .some(.rightArrow): select(selectedIndex + 1)
        default: super.keyDown(with: event)
        }
    }

    /// Lays the tabs out again, which re-resolves their colours, in the appearance the tabs now draw in.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Lays the tabs out 20 pt apart and draws the underline under the selected one.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        var x: CGFloat = 0
        for (index, tab) in tabs.enumerated() {
            let selected = index == selectedIndex
            tab.state = selected ? .on : .off
            var attributes = FabricFont.attributes(.sheetTab)
            attributes[.foregroundColor] = FabricColor.resolved(selected ? .bodyText : .metaText, in: appearance).color
            tab.attributedTitle = NSAttributedString(string: tab.title, attributes: attributes)
            let width = tab.attributedTitle.size().width.rounded(.up)
            tab.frame = CGRect(x: x, y: 6, width: width, height: 20)
            x += width + FabricMetric[.tabGap]
        }
        if tabs.indices.contains(selectedIndex) {
            let tab = tabs[selectedIndex]
            let thickness = FabricMetric[.tabUnderline]
            underline.frame = CGRect(x: tab.frame.minX, y: bounds.height - thickness, width: tab.frame.width, height: thickness)
            underline.cornerRadius = FabricMetric[.tabUnderlineRadius]
            underline.backgroundColor = keyState == .key
                ? FabricColor.resolved(.tabUnderline, in: appearance).color.cgColor
                : FabricColor.resolved(.tabUnderlineNotKey, in: appearance).color.cgColor
        }
    }
}

/// A row of a content card (C67).
nonisolated package enum ContentCardRow: Sendable, Hashable {
    /// The label in 13 pt Bold over the value in 13 pt `metaText`, with "Edit" in `link` where the person may change it.
    case labelValue(label: String, value: String, edit: String?)
    /// The title in 14 pt and the value trailing in 14 pt `metaText`: no control, not in the key-view loop, one
    /// static text element for VoiceOver (CR-W14-21).
    case staticValue(title: String, value: String?)
    /// An action: the title in `link`, a destructive one in `destructive`.
    case action(title: String, isDestructive: Bool)
}

/// A content card (C67, replacing revision 2's grouped box): radius 12, a 1 pt `hairline` edge on `cardBackground`,
/// rows separated by hairlines inset 16 pt at both ends, rows at least 44 pt with 16 pt insets.
package final class ContentCardView: NSView {
    /// The rows.
    package let rows: [ContentCardRow]
    /// One view per row.
    package private(set) var rowViews: [NSView] = []
    /// The separators.
    private var separators: [CALayer] = []
    /// The 1 pt `hairline` edge, drawn inside the card's outline.
    private let edge = InsideEdgeLayer()
    /// The contrast of the appearance the card was made in: the edge and the separators take the increased-contrast
    /// `hairline` under Increase Contrast (2.6.6, 2.9.9), as the rows' text does.
    package let contrast: ContrastSetting

    /// A card of `rows`.
    package init(rows: [ContentCardRow], width: CGFloat, appearance: DesignAppearance) {
        self.rows = rows
        contrast = ContrastSetting(appearance)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(rows.count) * Self.minimumRow))
        wantsLayer = true
        layer?.addSublayer(edge)
        rowViews = rows.map { Self.view(for: $0, appearance: appearance) }
        rowViews.forEach(addSubview)
        applyColours()
    }

    /// Cards are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The smallest row.
    package static let minimumRow: CGFloat = 44
    /// The row insets.
    package static let inset: CGFloat = 16

    /// The view for one row.
    private static func view(for row: ContentCardRow, appearance: DesignAppearance) -> NSView {
        let container = FlippedRowView()
        switch row {
        case .labelValue(let label, let value, let edit):
            container.addSubview(stateLabel(label, role: .sheetCardLabel, colour: .fixed(.bodyText), appearance: appearance, lines: 1, alignment: .natural))
            container.addSubview(stateLabel(value, role: .sheetCardValue, colour: .fixed(.metaText), appearance: appearance, alignment: .natural))
            if let edit {
                // C67: "Edit" is 13 pt Semibold `link`, lighter than the row's Bold label; 2.2 gives it no role of its
                // own beside `sheetCardValue`.
                let link = stateLabel(edit, role: .sheetCardValue, colour: .fixed(.link), appearance: appearance, lines: 1, alignment: .natural)
                let semibold = NSMutableAttributedString(attributedString: link.attributedStringValue)
                semibold.addAttribute(.font, value: FabricFont.font(size: 13, weight: .semibold, design: .standard), range: NSRange(location: 0, length: semibold.length))
                link.attributedStringValue = semibold
                link.setVoiceOverRole(.link)
                container.addSubview(link)
            }
        case .staticValue(let title, let value):
            container.addSubview(stateLabel(title, role: .prefsBody, colour: .fixed(.bodyText), appearance: appearance, lines: 1, alignment: .natural))
            if let value {
                container.addSubview(stateLabel(value, role: .prefsBody, colour: .fixed(.metaText), appearance: appearance, lines: 1, alignment: .natural))
            }
            container.setAccessibilityElement(true)
            container.setAccessibilityRole(.staticText)
            container.setAccessibilityLabel([title, value].compactMap { $0 }.joined(separator: ", "))
            container.subviews.forEach { $0.hideFromVoiceOver() }
        case .action(let title, let isDestructive):
            let label = stateLabel(title, role: .prefsBody, colour: .fixed(isDestructive ? .destructive : .link), appearance: appearance, lines: 1, alignment: .natural)
            label.setVoiceOverRole(.button)
            container.addSubview(label)
        }
        return container
    }

    /// Lays out each row at least 44 pt with its separators.
    override package func layout() {
        super.layout()
        separators.forEach { $0.removeFromSuperlayer() }
        separators = []
        var y: CGFloat = 0
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        for (index, view) in rowViews.enumerated() {
            let labels = view.subviews
            let width = bounds.width - 2 * Self.inset
            var height: CGFloat = 0
            switch rows[index] {
            case .labelValue:
                var inner: CGFloat = 10
                for (labelIndex, label) in labels.enumerated() where labelIndex < 2 {
                    let size = label.fittingSize
                    label.frame = CGRect(x: Self.inset, y: inner, width: min(width, size.width), height: size.height)
                    inner += size.height + 2
                }
                if labels.count > 2 {
                    let edit = labels[2]
                    edit.frame = CGRect(origin: CGPoint(x: bounds.width - Self.inset - edit.fittingSize.width, y: 10), size: edit.fittingSize)
                }
                height = max(Self.minimumRow, inner + 8)
            case .staticValue, .action:
                height = Self.minimumRow
                for (labelIndex, label) in labels.enumerated() {
                    let size = label.fittingSize
                    let x = labelIndex == 0 ? Self.inset : bounds.width - Self.inset - size.width
                    label.frame = CGRect(x: x, y: ((height - size.height) / 2).rounded(), width: min(width, size.width), height: size.height)
                }
            }
            view.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
            if index < rowViews.count - 1 {
                let line = CALayer()
                line.frame = CGRect(x: Self.inset, y: y - 0.5, width: bounds.width - 2 * Self.inset, height: 1)
                line.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
                layer?.addSublayer(line)
                separators.append(line)
            }
        }
        if abs(frame.height - y) > 0.5 {
            setFrameSize(NSSize(width: frame.width, height: y))
        }
        applyColours()
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The fill, the radius and the edge.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        layer?.cornerRadius = FabricMetric[.bannerRadius]
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        edge.place(in: bounds, radius: FabricMetric[.bannerRadius], width: 1, colour: FabricColor.resolved(.hairline, in: appearance).color.cgColor)
    }
}

/// A content card row's container, laid out from the top.
final class FlippedRowView: NSView {
    /// Rows lay their lines out top to bottom.
    override var isFlipped: Bool {
        true
    }
}

/// A transient confirmation (C70): a 28 pt capsule of regular glass with a 13 pt symbol and a 13 pt Semibold label in
/// the system label colour, 12 pt padding; no button, not focusable, announced to VoiceOver. Under Reduce Transparency
/// an opaque `floatingPillOpaque` capsule with a 1 pt `hairline`. It tells its presenter while the pointer is over it
/// (`PointerHover`, where the window hits it), which holds its departure; it takes no click, so it keeps the arrow.
package final class ToastView: NSView, PointerHoverable {
    /// The hover that holds the departure: only where the pointer is over the toast and nothing lies over it.
    private let pointerHover = PointerHover(activity: .activeAlways)
    /// Whether the pointer is over the toast.
    package private(set) var isHovered = false
    /// Hears the pointer come over the toast and leave it.
    package var onHover: (Bool) -> Void = { _ in }

    /// The pointer came over the toast or left it.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
        onHover(hovered)
    }
    /// What the toast confirms.
    package let toast: Toast
    /// The capsule: glass, or the opaque form under Reduce Transparency.
    package let capsule: NSView
    /// The symbol.
    package let symbol = NSImageView()
    /// The label.
    package let label: NSTextField
    /// The contrast the toast was made for, which its opaque form's colours take in every appearance.
    private let contrast: ContrastSetting
    /// The opaque form's 1 pt edge; none on glass.
    private let edge: InsideEdgeLayer?

    /// A toast for `toast`.
    package init(_ toast: Toast, text: String, transparency: TransparencySetting, appearance: DesignAppearance) {
        self.toast = toast
        contrast = ContrastSetting(appearance)
        label = NSTextField(labelWithString: text)
        label.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        label.textColor = FabricColor.color(.glassLabel)
        symbol.image = FabricSymbol.image(SymbolUse(toast.symbol, 13))
        symbol.contentTintColor = FabricColor.color(.glassLabel)
        switch transparency {
        case .standard:
            let glass = NSGlassEffectView()
            glass.cornerRadius = Self.height / 2
            capsule = glass
        case .reduced:
            let opaque = NSView()
            opaque.wantsLayer = true
            opaque.layer?.cornerRadius = Self.height / 2
            capsule = opaque
        }
        edge = transparency == .reduced ? InsideEdgeLayer() : nil
        label.sizeToFit()
        let width = (Self.padding * 2 + 16 + 6 + label.frame.width).rounded(.up)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: Self.height))
        capsule.frame = bounds
        if let edge {
            capsule.layer?.addSublayer(edge)
        }
        applyColours(in: appearance)
        addSubview(capsule)
        let content = NSView(frame: bounds)
        symbol.frame = CGRect(x: Self.padding, y: (Self.height - 16) / 2, width: 16, height: 16)
        label.frame.origin = CGPoint(x: Self.padding + 16 + 6, y: ((Self.height - label.frame.height) / 2).rounded())
        content.addSubview(symbol)
        content.addSubview(label)
        if let glass = capsule as? NSGlassEffectView {
            glass.contentView = content
        } else {
            capsule.addSubview(content)
        }
        setAccessibilityElement(false)
        pointerHover.install(on: self)
    }

    /// Toasts are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the opaque form's colours in the appearance the toast now draws in.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours(in: DesignAppearance(effectiveAppearance, contrast: contrast))
    }

    /// The opaque form's fill and edge in `appearance`; glass takes its own.
    private func applyColours(in appearance: DesignAppearance) {
        guard let edge else {
            return
        }
        capsule.layer?.backgroundColor = FabricColor.resolved(.floatingPillOpaque, in: appearance).color.cgColor
        edge.place(in: capsule.bounds, radius: Self.height / 2, width: 1, colour: FabricColor.resolved(.hairline, in: appearance).color.cgColor)
    }

    /// The capsule's height.
    package static let height: CGFloat = 28
    /// The horizontal padding.
    package static let padding: CGFloat = 12
    /// How long a toast stays (C70: 2.5 s, paused while the pointer is over it).
    package static let onScreen: Duration = .milliseconds(2_500)
    /// The gap above the composer or join bar.
    package static let aboveComposer: CGFloat = 12

    /// A toast never takes focus.
    override package var acceptsFirstResponder: Bool {
        false
    }
}

/// The only actions that show a toast (C70, `toastsOnlyForTheListedActions`). Errors are never toasts.
nonisolated package enum Toast: Sendable, Hashable {
    /// Copy Link and Copy Link to Conversation: "Link copied".
    case linkCopied
    /// A code block's copy button: "Copied".
    case codeCopied
    /// Forward… to another conversation: "Forwarded to design-review".
    case forwarded(destination: String)
    /// A withdrawn request to join, after its room disappears from the list.
    case joinRequestWithdrawn
    /// A declined invitation the server took, after its room leaves the window.
    case invitationDeclined

    /// The toast's words, from the string table.
    package var text: String {
        switch self {
        case .linkCopied: L10n.designToastLinkCopied()
        case .codeCopied: L10n.designToastCopied()
        case .forwarded(let destination): L10n.designToastForwarded(destination: destination)
        case .joinRequestWithdrawn: L10n.designToastJoinRequestWithdrawn()
        case .invitationDeclined: L10n.designToastInvitationDeclined()
        }
    }

    /// The toast's symbol.
    package var symbol: SymbolName {
        switch self {
        case .linkCopied: .link
        case .codeCopied: .docOnDoc
        case .forwarded: .arrowshapeTurnUpRight
        case .joinRequestWithdrawn, .invitationDeclined: .checkmark
        }
    }
}

/// Shows one toast at a time over a card (C70): a new toast replaces the one showing (`toastReplacesThePreviousOne`),
/// each is announced at medium priority (`toastIsAnnounced`), and each leaves after `ToastView.onScreen` on the clock
/// the presenter is given, never on a timer of its own. While the pointer is over the toast its departure is held; when
/// the pointer leaves, the toast stays a whole `ToastView.onScreen` again, so it never vanishes under the reader.
@MainActor
package final class ToastPresenter {
    /// Where the toast is placed: the card's floating-controls view.
    package let host: NSView
    /// Turns a toast into its words.
    package let words: (Toast) -> String
    /// Schedules the toast's departure on the injected clock; returns what cancels it.
    package let schedule: (Duration, @escaping @MainActor () -> Void) -> ToastDeparture
    /// Posts the announcement (production: `NSAccessibility.post(element:notification:userInfo:)`).
    package let announce: (String) -> Void
    /// The toast showing now.
    package private(set) var showing: ToastView?
    /// The departure of the toast showing.
    private var departure: ToastDeparture?

    /// A presenter over `host`; the words default to the string table's.
    package init(
        host: NSView, words: @escaping (Toast) -> String = { $0.text }, schedule: @escaping (Duration, @escaping @MainActor () -> Void) -> ToastDeparture,
        announce: @escaping (String) -> Void
    ) {
        self.host = host
        self.words = words
        self.schedule = schedule
        self.announce = announce
    }

    /// Shows `toast` centred on the host, `bottomInset` above its bottom (the composer's top plus 12 pt).
    package func show(_ toast: Toast, bottomInset: CGFloat, options: DisplayOptions) {
        dismiss()
        let text = words(toast)
        let view = ToastView(toast, text: text, transparency: options.transparency, appearance: DesignAppearance(host.effectiveAppearance, contrast: options.contrast))
        view.frame.origin = CGPoint(x: ((host.bounds.width - view.frame.width) / 2).rounded(), y: bottomInset + ToastView.aboveComposer)
        host.addSubview(view)
        showing = view
        announce(text)
        view.onHover = { [weak self, weak view] hovered in
            guard let self, let view, self.showing === view else {
                return
            }
            if hovered {
                self.departure?.cancel()
                self.departure = nil
            } else {
                self.scheduleDeparture(of: view)
            }
        }
        scheduleDeparture(of: view)
    }

    /// Schedules `view`'s departure after `ToastView.onScreen`, in place of any scheduled.
    private func scheduleDeparture(of view: ToastView) {
        departure?.cancel()
        departure = schedule(ToastView.onScreen) { [weak self, weak view] in
            guard let self, let view, self.showing === view, !view.isHovered else {
                return
            }
            self.dismiss()
        }
    }

    /// Removes the toast showing.
    package func dismiss() {
        departure?.cancel()
        departure = nil
        showing?.removeFromSuperview()
        showing = nil
    }
}

/// Cancels a scheduled toast departure.
@MainActor
package struct ToastDeparture {
    /// The cancellation.
    package let cancel: () -> Void

    /// A departure cancelled by `cancel`.
    package init(cancel: @escaping () -> Void) {
        self.cancel = cancel
    }
}
