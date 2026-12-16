package import AppKit
internal import FabricComponents
internal import FabricTextLayout

/// One signed-in account as Slack's workspace switcher lists it: its tile, its name over its server, and the keys that
/// switch to it, if any.
package struct AccountSwitcherEntry {
    /// The account's tile, as the rail draws it.
    package let tile: NSImage
    /// The account's name.
    package let name: String
    /// The account's server.
    package let server: String
    /// The keys that switch to it, as a menu writes them, or nil.
    package let keys: String?
    /// Whether the window shows it, which rings its tile.
    package let isShown: Bool
    /// Switches the window to it.
    package let choose: @MainActor () -> Void

    /// An account's entry.
    package init(tile: NSImage, name: String, server: String, keys: String?, isShown: Bool, choose: @escaping @MainActor () -> Void) {
        self.tile = tile
        self.name = name
        self.server = server
        self.keys = keys
        self.isShown = isShown
        self.choose = choose
    }
}

/// Slack's workspace switcher, the card the account tile shows while the pointer rests on it: a row per signed-in account,
/// then Add account….
@MainActor
package final class AccountSwitcherCard: NSViewController {
    /// The card's width, Slack's.
    package static let width: CGFloat = 360
    /// The room above and under the rows, Slack's.
    static let padding: CGFloat = 4
    /// A row's height, Slack's.
    static let rowHeight: CGFloat = 52

    /// The accounts.
    private let entries: [AccountSwitcherEntry]
    /// The last row's title.
    private let addTitle: String
    /// The last row's action.
    private let add: @MainActor () -> Void
    /// Called once a row is chosen, before its action, so the card closes first.
    package var chosen: @MainActor () -> Void = {}

    /// A card of `entries`, then a row titled `addTitle` that runs `add`.
    package init(entries: [AccountSwitcherEntry], addTitle: String, add: @escaping @MainActor () -> Void) {
        self.entries = entries
        self.addTitle = addTitle
        self.add = add
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: Self.width, height: Self.height(rows: entries.count + 1))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    /// The card's height for `rows` rows.
    package static func height(rows: Int) -> CGFloat {
        padding * 2 + rowHeight * CGFloat(rows)
    }

    /// The rows, top to bottom.
    package private(set) var rows: [AccountSwitcherRowView] = []

    override package func loadView() {
        let view = NSView(frame: CGRect(origin: .zero, size: preferredContentSize))
        view.setAccessibilityRole(.menu)
        var rows: [AccountSwitcherRowView] = entries.map { entry in
            AccountSwitcherRowView(content: .account(entry)) { [weak self] in
                self?.chosen()
                entry.choose()
            }
        }
        rows.append(AccountSwitcherRowView(content: .add(addTitle)) { [weak self] in
            self?.chosen()
            self?.add()
        })
        for (index, row) in rows.enumerated() {
            let top = Self.padding + Self.rowHeight * CGFloat(index + 1)
            row.frame = CGRect(x: 0, y: preferredContentSize.height - top, width: Self.width, height: Self.rowHeight)
            row.autoresizingMask = [.width, .minYMargin]
            view.addSubview(row)
        }
        self.rows = rows
        self.view = view
    }
}

/// A row of the account switcher, drawn as Slack draws it: lit under the pointer, chosen with a click.
@MainActor
package final class AccountSwitcherRowView: NSView {
    /// What a row shows.
    enum Content {
        /// An account.
        case account(AccountSwitcherEntry)
        /// The Add account row and its title.
        case add(String)
    }

    /// The tile's side and its place in the row, Slack's.
    private static let tile = CGRect(x: 16, y: 7, width: 36, height: 36)
    /// The tile's corner radius, Slack's 22.2 % of its side.
    private static let tileRadius: CGFloat = 8
    /// The ring round the shown account's tile: its gap and its width.
    private static let ringGap: CGFloat = 2
    private static let ringWidth: CGFloat = 2
    /// Where the words start.
    private static let textLeading: CGFloat = 64
    /// Where the keys end, from the row's trailing edge.
    private static let keysTrailing: CGFloat = 16
    /// The tops and heights of the lines Slack sets: the name, the server, the keys, the Add row's title.
    private static let nameLine = (top: CGFloat(5), height: CGFloat(22))
    private static let serverLine = (top: CGFloat(27), height: CGFloat(18))
    private static let keysLine = (top: CGFloat(16), height: CGFloat(18))
    private static let addLine = (top: CGFloat(16), height: CGFloat(18))
    /// The + glyph's box in the Add row.
    private static let plusBox = CGRect(x: 24, y: 15, width: 20, height: 20)

    /// What it shows.
    let content: Content
    /// Runs on a click.
    private let action: @MainActor () -> Void
    /// Whether the pointer is on it.
    package private(set) var isLit = false
    /// The pointer's area.
    private var area: NSTrackingArea?

    /// A row showing `content` that runs `action` when clicked.
    init(content: Content, action: @escaping @MainActor () -> Void) {
        self.content = content
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        switch content {
        case .account(let entry): setAccessibilityLabel(entry.name + ", " + entry.server)
        case .add(let title): setAccessibilityLabel(title)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override package var isFlipped: Bool { true }

    /// The row's title, as VoiceOver and tests read it.
    package var title: String {
        switch content {
        case .account(let entry): entry.name
        case .add(let title): title
        }
    }

    /// The row's keys, as drawn.
    package var keys: String? {
        if case .account(let entry) = content { entry.keys } else { nil }
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override package func mouseEntered(with event: NSEvent) {
        setLit(true)
    }

    override package func mouseExited(with event: NSEvent) {
        setLit(false)
    }

    /// Lights the row or puts it out.
    package func setLit(_ lit: Bool) {
        guard lit != isLit else { return }
        isLit = lit
        needsDisplay = true
    }

    override package func mouseDown(with event: NSEvent) {}

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            press()
        }
    }

    override package func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    /// Runs the row's action.
    package func press() {
        action()
    }

    override package func draw(_ dirtyRect: NSRect) {
        if isLit {
            FabricColor.color(.menuCardHighlight).setFill()
            bounds.fill()
        }
        let lit = isLit ? FabricColor.color(.menuCardHighlightText) : nil
        switch content {
        case .account(let entry):
            drawTile(entry)
            let name = FabricFont.font(size: 15, weight: .bold, design: .standard)
            let small = FabricFont.font(size: 13, weight: .regular, design: .standard)
            let keysWidth = entry.keys.map { Self.width(of: $0, small) } ?? 0
            let room = bounds.width - Self.textLeading - Self.keysTrailing - (keysWidth > 0 ? keysWidth + Self.keysTrailing : 0)
            Self.draw(entry.name, font: name, colour: lit ?? FabricColor.color(.bodyText), x: Self.textLeading, width: room, line: Self.nameLine)
            Self.draw(entry.server, font: small, colour: lit ?? FabricColor.color(.bodyText), x: Self.textLeading, width: room, line: Self.serverLine)
            if let keys = entry.keys {
                let x = bounds.width - Self.keysTrailing - keysWidth
                Self.draw(keys, font: small, colour: lit ?? FabricColor.color(.menuCardHeading), x: x, width: keysWidth, line: Self.keysLine)
            }
        case .add(let title):
            let tile = NSBezierPath(roundedRect: Self.tile, xRadius: Self.tileRadius, yRadius: Self.tileRadius)
            FabricColor.color(.suggestionDefault).setFill()
            tile.fill()
            let ink = lit ?? FabricColor.color(.menuCardText)
            let plus = InteractionInk.tinted(SlackGlyph.plus.image(width: Self.plusBox.width, label: ""), ink)
            plus.draw(in: Self.plusBox, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let font = FabricFont.font(size: 15, weight: .regular, design: .standard)
            Self.draw(title, font: font, colour: ink, x: Self.textLeading, width: bounds.width - Self.textLeading - Self.keysTrailing, line: Self.addLine)
        }
    }

    /// The account's tile, rounded, with Slack's ring round the shown account's.
    private func drawTile(_ entry: AccountSwitcherEntry) {
        let tile = NSBezierPath(roundedRect: Self.tile, xRadius: Self.tileRadius, yRadius: Self.tileRadius)
        NSGraphicsContext.saveGraphicsState()
        tile.addClip()
        entry.tile.draw(in: Self.tile, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard entry.isShown else { return }
        let reach = Self.ringGap + Self.ringWidth / 2
        let ring = NSBezierPath(
            roundedRect: Self.tile.insetBy(dx: -reach, dy: -reach), xRadius: Self.tileRadius + reach, yRadius: Self.tileRadius + reach)
        ring.lineWidth = Self.ringWidth
        FabricColor.color(.menuCardHeading).setStroke()
        ring.stroke()
    }

    /// The width `text` takes in `font`.
    private static func width(of text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Draws `text` on one line, cut with an ellipsis past `width`, centred in the line box `line` as a browser sets it.
    private static func draw(_ text: String, font: NSFont, colour: NSColor, x: CGFloat, width: CGFloat, line: (top: CGFloat, height: CGFloat)) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let glyphs = font.ascender - font.descender
        let top = line.top + (line.height - glyphs) / 2
        (text as NSString).draw(
            with: CGRect(x: x, y: top, width: max(width, 0), height: glyphs), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: style])
    }
}
