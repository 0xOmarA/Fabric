package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// Everyone who reacted to a message (owner report R3 of 2026-11-17; DESIGN.md C66's popover list, used by C49): a title
/// row, then one group per reaction in the pills' order, each a 28 pt header row (the emoji and its name in 12.5 pt
/// semibold, the count trailing in `metaText`) and a 28 pt row per person, the earliest first (a 20 pt avatar with radius
/// 5, the name in 13 pt, "You" for the account, when they reacted trailing in 12 pt `metaText`). 300 pt wide, up to
/// 420 pt tall, scrolling past that. It opens from the message menu's View reactions in a transient popover, which Escape
/// or a click outside closes; every row is a VoiceOver element that reads as it shows.
///
/// ```swift
/// let list = ReactionsListController(reactions: header.reactions, times: model.formatter)
/// list.show(await model.reactions(of: event))
/// ```
@MainActor
package final class ReactionsListController: NSViewController {
    /// The list's width.
    package static let width: CGFloat = 300
    /// The tallest the list grows before it scrolls.
    package static let maximumHeight: CGFloat = 420
    /// The title row's height.
    static let titleHeight: CGFloat = 36
    /// A header or person row's height.
    static let rowHeight: CGFloat = 28
    /// The gap between groups.
    static let groupGap: CGFloat = 8

    /// The pills of the message, which order the groups and give the counts until the read lands.
    private let reactions: [ReactionItem]
    /// Writes when each person reacted.
    private let times: TimeFormatter
    /// The account's media source.
    private weak var avatars: (any RoomAvatarImages)?
    /// The rows under the title, in order (tests read them).
    package private(set) var rows: [ReactionsListRow] = []
    /// The scroll view holding the rows.
    private let scroll = NSScrollView()
    /// The rows' document view.
    private let document = ReactionsListDocument()

    /// A list of `reactions`' people, reading until `show(_:)` gives them.
    package init(reactions: [ReactionItem], times: TimeFormatter, avatars: (any RoomAvatarImages)? = nil) {
        self.reactions = reactions
        self.times = times
        self.avatars = avatars
        super.init(nibName: nil, bundle: nil)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The title, then the scrolling rows; the groups' headers while the read is under way.
    override package func loadView() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.titleHeight + Self.rowHeight))
        let title = NSTextField(labelWithString: L10n.reactionsListTitle())
        title.font = FabricFont.font(size: 13.5, weight: .semibold, design: .standard)
        title.textColor = FabricColor.color(.bodyText)
        title.setVoiceOverRole(.staticText)
        title.translatesAutoresizingMaskIntoConstraints = true
        title.frame = CGRect(x: 14, y: Self.rowHeight, width: Self.width - 28, height: Self.titleHeight)
        title.autoresizingMask = [.minYMargin]
        root.addSubview(title)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.autoresizingMask = [.width, .height]
        root.addSubview(scroll)
        root.setAccessibilityLabel(L10n.reactionsListTitle())
        view = root
        show(.groups(reactions.map { ReactionListGroup(key: $0.key, people: []) }), reading: true)
    }

    /// Shows the people `list` names, each group under the pill of the same key, in the pills' order; a group the pills
    /// do not show comes last. `.unknown` keeps the headers and says the people cannot be shown.
    package func show(_ list: ReactionsList) {
        // The view first: its first load shows the groups still reading, which must not come after the people.
        loadViewIfNeeded()
        show(list, reading: false)
    }

    /// `groups` in the order of `reactions`' pills, a group no pill shows last.
    static func ordered(_ groups: [ReactionListGroup], as reactions: [ReactionItem]) -> [ReactionListGroup] {
        var ordered: [ReactionListGroup] = []
        for reaction in reactions {
            for group in groups where group.key == reaction.key {
                ordered.append(group)
            }
        }
        for group in groups where !ordered.contains(group) {
            ordered.append(group)
        }
        return ordered
    }

    /// How many reacted with `key` as its pill says, 0 for a key no pill shows.
    static func pillCount(of key: String, in reactions: [ReactionItem]) -> Int64 {
        for reaction in reactions where reaction.key == key {
            return reaction.count
        }
        return 0
    }

    /// Lays out the rows of `list`.
    private func show(_ list: ReactionsList, reading: Bool) {
        var rows: [ReactionsListRow] = []
        var photos: [UserId: MxcUri] = [:]
        switch list {
        case .unknown:
            for reaction in reactions {
                rows.append(.header(key: reaction.key, name: EmojiNames.reaction(reaction.key), count: reaction.count))
            }
            rows.append(.notice(L10n.reactionsListUnavailable()))
        case .groups(let groups):
            for group in Self.ordered(groups, as: reactions) {
                let count = reading ? Self.pillCount(of: group.key, in: reactions) : Int64(group.people.count)
                rows.append(.header(key: group.key, name: EmojiNames.reaction(group.key), count: count))
                for person in group.people {
                    let name = person.isAccount ? L10n.actionsReactorYou() : SenderText.text(of: person.label).revealForDisplay()
                    rows.append(.person(user: person.user, name: name, time: times.moment(of: person.time)))
                    photos[person.user] = person.avatar
                }
            }
        }
        self.rows = rows
        document.show(rows, photos: photos, avatars: avatars)
        let height = min(Self.maximumHeight, Self.titleHeight + document.frame.height)
        view.setFrameSize(CGSize(width: Self.width, height: height))
        preferredContentSize = view.frame.size
        scroll.frame = CGRect(x: 0, y: 0, width: Self.width, height: height - Self.titleHeight)
    }
}

/// One row of the reactions list.
package enum ReactionsListRow: Sendable, Equatable {
    /// A reaction's header: its key, its name, how many reacted.
    case header(key: String, name: String, count: Int64)
    /// A person who reacted: their name ("You" for the account) and when.
    case person(user: UserId, name: String, time: String)
    /// A line in place of the people.
    case notice(String)

    /// What VoiceOver reads for the row.
    package var spoken: String {
        switch self {
        case .header(_, let name, let count): L10n.a11yReaction(reaction: name, count: Int(clamping: count))
        case .person(_, let name, let time): "\(name), \(time)"
        case .notice(let text): text
        }
    }
}

/// The rows of the reactions list, from the top.
final class ReactionsListDocument: NSView {
    /// Drawn from the top.
    override var isFlipped: Bool {
        true
    }

    /// Lays out one view per row, groups `groupGap` apart.
    func show(_ rows: [ReactionsListRow], photos: [UserId: MxcUri], avatars: (any RoomAvatarImages)?) {
        for view in subviews {
            view.removeFromSuperview()
        }
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if case .header = row, index > 0 {
                y += ReactionsListController.groupGap
            }
            let view = ReactionsListRowView(row: row, photos: photos, avatars: avatars)
            view.frame = CGRect(x: 0, y: y, width: ReactionsListController.width, height: ReactionsListController.rowHeight)
            addSubview(view)
            y += ReactionsListController.rowHeight
        }
        setFrameSize(CGSize(width: ReactionsListController.width, height: y + ReactionsListController.groupGap))
    }
}

/// One row: a header's emoji, name and count, or a person's avatar, name and time.
final class ReactionsListRowView: NSView {
    /// The row shown.
    let row: ReactionsListRow

    /// A view of `row`.
    init(row: ReactionsListRow, photos: [UserId: MxcUri] = [:], avatars: (any RoomAvatarImages)? = nil) {
        self.row = row
        super.init(frame: CGRect(x: 0, y: 0, width: ReactionsListController.width, height: ReactionsListController.rowHeight))
        let leading: CGFloat = 14
        let trailing = 14 + FormKit.listScrollerWidth
        switch row {
        case .header(let key, let name, let count):
            let title = Self.label("\(key)  \(name)", font: FabricFont.font(size: 12.5, weight: .semibold, design: .standard), colour: .bodyText)
            let number = Self.label(RowInteractionsLayout.countText(count), font: FabricFont.font(size: 12, weight: .regular, design: .monospacedDigits), colour: .metaText)
            number.alignment = .right
            title.frame = CGRect(x: leading, y: 6, width: bounds.width - leading - trailing - 48, height: 17)
            number.frame = CGRect(x: bounds.width - trailing - 44, y: 6, width: 44, height: 17)
            addSubview(title)
            addSubview(number)
        case .person(let user, let name, let time):
            let avatar = AvatarView(side: 20, surface: .card)
            avatar.show(.defaultAvatar(userID: user), photo: photos[user], from: avatars)
            avatar.frame = CGRect(x: leading, y: 4, width: 20, height: 20)
            avatar.setAccessibilityElement(false)
            let title = Self.label(name, font: FabricFont.font(size: 13, weight: .regular, design: .standard), colour: .bodyText)
            let when = Self.label(time, font: FabricFont.font(size: 12, weight: .regular, design: .standard), colour: .metaText)
            when.alignment = .right
            title.frame = CGRect(x: leading + 28, y: 5, width: bounds.width - leading - 28 - trailing - 110, height: 18)
            when.frame = CGRect(x: bounds.width - trailing - 106, y: 6, width: 106, height: 17)
            addSubview(avatar)
            addSubview(title)
            addSubview(when)
        case .notice(let text):
            let line = Self.label(text, font: FabricFont.font(size: 12, weight: .regular, design: .standard), colour: .metaText)
            line.frame = CGRect(x: leading, y: 6, width: bounds.width - leading - trailing, height: 17)
            addSubview(line)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(row.spoken)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override var isFlipped: Bool {
        true
    }

    /// A one-line label of `text`.
    private static func label(_ text: String, font: NSFont, colour: ColourRole) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = FabricColor.color(colour)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        // The row reads as one element; its words are not read twice.
        label.hideFromVoiceOver()
        return label
    }
}
