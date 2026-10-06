package import AppKit
package import FabricPresentation
internal import FabricStore

/// One room row (ES 1.8.4, 1.8.9): fixed height, reused, manually framed; it only assigns the texts the builder and
/// `RoomListText` computed. The row is one accessibility element reading "name, counts, preview"; a degraded room
/// shows its last good summary with a repair marker, so the list never empties (C88).
package final class RoomListRowView: NSTableRowView {
    /// The title, preview, badge and marker.
    private let texts = RowTextView()
    /// The avatar's initial.
    private let avatar = InitialAvatarView()
    /// The item shown.
    package private(set) var item: RoomListItem?
    /// The locale texts are formatted in.
    private var locale = Locale.autoupdatingCurrent
    /// The row density.
    private var density = RoomListDensity.comfortable
    /// Whether accessibility focus sits on the row.
    private var accessibilityFocus = RowFocus.unfocused
    /// Told when accessibility focus moves onto or off the row.
    package var onAccessibilityFocus: (RowFocus) -> Void = { _ in }

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(avatar)
        addSubview(texts)
        identifier = RoomListRowView.reuseIdentifier
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The reuse identifier of room rows.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.row")

    /// Subviews are framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The texts drawn (tests read them back).
    package var drawnLines: [RowLine] {
        texts.shownLines
    }

    /// Shows `item` at `density`.
    package func configure(_ item: RoomListItem, density: RoomListDensity, locale: Locale) {
        self.item = item
        self.density = density
        self.locale = locale
        avatar.show(initial: String(RoomListText.title(item.title, locale: locale).prefix(1)))
        needsLayout = true
    }

    /// Frames the avatar and the texts.
    package override func layout() {
        super.layout()
        guard let item else {
            return
        }
        let height = bounds.height
        let side = density.avatarSide
        avatar.frame = NSRect(x: 10, y: (height - side) / 2, width: side, height: side)
        texts.frame = bounds
        let left = 10 + side + 8
        let badgeWidth: CGFloat = 36
        let width = max(bounds.width - left - badgeWidth - 8, 0)
        var lines = [RowLine]()
        let title = RoomListText.title(item.title, locale: locale)
        let badge = RoomListText.badge(item.badge, locale: locale)
        switch density {
        case .comfortable:
            lines.append(RowLine(text: title, frame: NSRect(x: left, y: 8, width: width, height: 18), style: .sender))
            lines.append(RowLine(text: RoomListText.preview(item.preview), frame: NSRect(x: left, y: 27, width: width, height: 17), style: .secondary))
        case .compact:
            lines.append(RowLine(text: title, frame: NSRect(x: left, y: (height - 18) / 2, width: width, height: 18), style: .sender))
        }
        lines.append(RowLine(text: badge, frame: NSRect(x: bounds.width - badgeWidth - 8, y: (height - 18) / 2, width: badgeWidth, height: 18), style: .secondary, alignment: .trailing))
        if case .degraded = item.health {
            lines.append(RowLine(text: "⚠︎", frame: NSRect(x: bounds.width - badgeWidth - 26, y: (height - 18) / 2, width: 16, height: 18), style: .marker))
        }
        texts.show(lines)
    }

    /// The row's label.
    package override func accessibilityLabel() -> String? {
        item.map { RoomListText.accessibilityLabel(of: $0, locale: locale) }
    }

    /// Whether accessibility focus sits on the row.
    package override func isAccessibilityFocused() -> Bool {
        accessibilityFocus == .focused
    }

    /// Records accessibility focus set by an assistive application.
    package override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        accessibilityFocus = accessibilityFocused ? .focused : .unfocused
        onAccessibilityFocus(accessibilityFocus)
    }

    /// Forgets the item before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        item = nil
        accessibilityFocus = .unfocused
    }
}

/// A round avatar showing a name's initial until the room's image is wired in.
final class InitialAvatarView: NSView {
    /// The initial.
    private let label = RowTextView()

    /// An empty avatar.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(label)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The background lives on the layer.
    override var wantsUpdateLayer: Bool {
        true
    }

    /// Shows `initial`.
    func show(initial: String) {
        label.show([RowLine(text: initial, frame: NSRect(x: 0, y: 0, width: 0, height: 0), style: .sender, alignment: .center)])
        needsLayout = true
    }

    /// Centres the initial and rounds the layer.
    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.width / 2
        label.frame = bounds
        let lines = label.shownLines.map { line in
            RowLine(text: line.text, frame: NSRect(x: 0, y: (bounds.height - 18) / 2, width: bounds.width, height: 18), style: line.style, alignment: .center)
        }
        label.show(lines)
    }

    /// The avatar's background colour.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
}

/// How tall room rows are.
nonisolated package enum RoomListDensity: Sendable, Equatable {
    /// 52 pt rows with a preview line.
    case comfortable
    /// 32 pt rows with the title only.
    case compact

    /// The row height.
    package var rowHeight: CGFloat {
        switch self {
        case .comfortable: 52
        case .compact: 32
        }
    }

    /// The avatar's side.
    var avatarSide: CGFloat {
        switch self {
        case .comfortable: 36
        case .compact: 22
        }
    }
}
