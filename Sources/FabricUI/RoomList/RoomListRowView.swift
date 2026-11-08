package import AppKit
package import FabricPresentation
internal import FabricStore

/// One room row (ES 1.8.4, 1.8.9): fixed height, reused, manually framed; it only assigns the texts the builder and
/// `RoomListText` computed. The row is one accessibility element reading "name, counts, preview"; a degraded room
/// shows its last good summary with a repair marker, so the list never empties (C88).
package final class RoomListRowView: NSTableRowView {
    /// The title, preview, badge and marker.
    private let texts = RowTextView()
    /// The avatar: the room's image, or its initial.
    private let avatar = InitialAvatarView()

    /// Whether the row shows the room's avatar image (tests and diagnostics).
    package var showsAvatarImage: Bool {
        avatar.showsImage
    }
    /// The item shown.
    package private(set) var item: RoomListItem?
    /// The locale texts are formatted in.
    private var locale = Locale.autoupdatingCurrent
    /// The row density.
    private var density = RoomListDensity.comfortable
    /// Whether accessibility focus sits on the row.
    private var accessibilityFocus = RowFocus.unfocused
    /// The avatar image the row subscribed to, released when the row shows another room or is reused.
    private var avatarImage = RowAvatarSubscription.none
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

    /// The pixels per point avatars are decoded for: a 2× display's, so they stay sharp on every Mac display (the server's
    /// `crop96` covers both densities).
    private static let avatarScale: CGFloat = 2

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

    /// Shows `item` at `density`, its avatar image from `avatars` (its initial until the image is decoded).
    package func configure(_ item: RoomListItem, density: RoomListDensity, locale: Locale, avatars: any RoomAvatarImages) {
        let previous = self.item
        self.item = item
        self.density = density
        self.locale = locale
        guard previous?.id != item.id || previous?.avatar != item.avatar || self.density != density else {
            needsLayout = true
            return
        }
        releaseAvatar()
        avatar.show(initial: String(RoomListText.title(item.title, locale: locale).prefix(1)))
        if case .media(let uri) = item.avatar {
            let pixels = Int((density.avatarSide * Self.avatarScale).rounded())
            let shown = item.id
            let token = avatars.subscribe(uri, pixels: pixels) { [weak self] image in
                guard let self, self.item?.id == shown else {
                    return
                }
                self.avatar.show(image: image)
            }
            avatarImage = .subscribed(token, AvatarSourceReference(source: avatars))
        }
        needsLayout = true
    }

    /// Gives the avatar subscription back, to its source while that source is alive: a source that went has cancelled
    /// its reads and given its subscriptions back itself.
    private func releaseAvatar() {
        if case .subscribed(let token, let reference) = avatarImage {
            reference.source?.release(token)
        }
        avatarImage = .none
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

    /// Forgets the item and its avatar before reuse.
    package override func prepareForReuse() {
        super.prepareForReuse()
        releaseAvatar()
        item = nil
        accessibilityFocus = .unfocused
    }

    /// A row the table lets go of without reusing it gives its avatar back too, so no avatar interest outlives its row
    /// (C78, CR-W13-170).
    isolated deinit {
        releaseAvatar()
    }
}

/// The avatar subscription of a row.
private enum RowAvatarSubscription {
    /// None.
    case none
    /// Subscribed with this token to the referenced source.
    case subscribed(MediaInterestToken, AvatarSourceReference)
}

/// A row's reference to the avatar source it subscribed to: weak, because the source belongs to the account's session
/// and a row view can outlive it (AppKit may keep a table that had keyboard focus after its window went). A strong
/// reference would keep the source alive, and with it every read it runs (C77, CR-W13-170).
private struct AvatarSourceReference {
    /// The source while its owner holds it.
    weak var source: (any RoomAvatarImages)?
}

/// A round avatar showing the room's image once decoded, its name's initial until then.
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
        layer?.contents = nil
        label.isHidden = false
        label.show([RowLine(text: initial, frame: NSRect(x: 0, y: 0, width: 0, height: 0), style: .sender, alignment: .center)])
        needsLayout = true
    }

    /// Shows the room's decoded image instead of the initial.
    func show(image: CGImage) {
        layer?.contents = image
        layer?.contentsGravity = .resizeAspectFill
        label.isHidden = true
    }

    /// Whether the decoded image is shown (tests and diagnostics).
    var showsImage: Bool {
        layer?.contents != nil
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
        layer?.backgroundColor = LegacyStyle.placeholderFill.cgColor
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
