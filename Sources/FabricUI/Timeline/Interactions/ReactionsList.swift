package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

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
package final class ReactionsListController: ProgrammaticViewController {
    /// The shipped width and scroll cap come from the common reaction surface.
    package static let width = ReactionsPopoverView.width
    /// The tallest the list grows before it scrolls.
    package static let maximumHeight = ReactionsPopoverView.maximumHeight
    /// The compact group and person anatomy.
    private static let variant = CompactListRowVariant.reaction(scroller: FormKit.listScrollerWidth)

    /// The pills of the message, which order the groups and give the counts until the read lands.
    var reactions: [ReactionItem]
    var event: EventId?
    var readingPeople: ModelTask?
    /// Writes when each person reacted.
    private let times: TimeFormatter
    /// The present, which the short times are relative to ("3:28 AM" today, "Yesterday", "Oct 28th"; C-416).
    private let now: () -> Date
    /// The account's media source.
    private weak var avatars: (any RoomAvatarImages)?
    /// The rows under the title, in order (tests read them).
    package private(set) var rows: [ReactionsListRow] = []
    /// The view keeps the known groups while it waits for the people.
    private let wait: @MainActor () async throws -> Void
    /// The native presenter follows the view's fitted height as the data arrives.
    package var fitPopover: (CGSize) -> Void = { _ in }
    /// The height the list asks for before its presenter's limit.
    package var naturalHeight: CGFloat { surface.naturalHeight }
    /// The shortest list worth showing: the title and two rows.
    package var minimumHeight: CGFloat { surface.minimumHeight }
    /// The tallest the presenter has room for (C-415); the people scroll past it.
    package var heightLimit: CGFloat {
        get { surface.heightLimit }
        set { surface.heightLimit = newValue }
    }
    /// The shared result surface.
    private lazy var surface = ReactionsPopoverView(
        title: L10n.reactionsListTitle(),
        font: FabricFont.font(size: ReactionsPopoverView.titlePointSize, weight: .semibold, design: .standard), ink: FabricColor.color(.bodyText),
        variant: Self.variant, loadingLabel: L10n.designLoading()
    ) { appearance in
        FabricColor.resolved(SkeletonSurface.card.role, in: DesignAppearance(appearance)).color
    }

    /// A list of `reactions`' people, reading until `show(_:)` gives them. `wait` ends the grace period before the
    /// loading rows appear, on the host's clock; without one the grace period never ends and only the headers show.
    package init(
        reactions: [ReactionItem], times: TimeFormatter, avatars: (any RoomAvatarImages)? = nil, now: @escaping () -> Date = Date.init,
        wait: @escaping @MainActor () async throws -> Void = { throw CancellationError() }
    ) {
        self.reactions = reactions
        self.times = times
        self.now = now
        self.avatars = avatars
        self.wait = wait
        super.init()
    }

    /// The title, then the scrolling rows; the groups' headers while the read is under way.
    override package func loadView() {
        view = surface
        surface.sizeChanged = { [weak self] size in
            self?.preferredContentSize = size
            self?.fitPopover(size)
        }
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
        let style = RelativeTimeStyle(formatter: times)
        let present = now()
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
                    let time = person.time.map { style.resultTime(of: TimeFormatter.date(of: $0), now: present) } ?? L10n.reactionsListPending()
                    rows.append(.person(user: person.user, name: name, time: time))
                    photos[person.user] = person.avatar
                }
            }
        }
        self.rows = rows
        let arranged = rows.map { row -> ReactionsPopoverView.Row in
            let view = Self.view(for: row, photos: photos, avatars: avatars)
            if case .header = row { return .init(view: view, startsGroup: true) }
            return .init(view: view)
        }
        if reading {
            surface.beginReading(arranged, wait: wait)
        } else {
            _ = surface.show(arranged)
        }
    }

    /// Supplies the data and typography of a reaction row to the compact kit.
    private static func view(for row: ReactionsListRow, photos: [UserId: MxcUri], avatars: (any RoomAvatarImages)?) -> CompactListRowView {
        switch row {
        case .header(let key, let name, let count):
            let view = CompactListRowView(variant: variant, role: .group, spoken: row.spoken)
            show("\(key)  \(name)", font: FabricFont.font(.popoverGroup), ink: .bodyText, in: view.title)
            show(RowInteractionsLayout.countText(count), font: FabricFont.font(size: FabricFont.font(.popoverDetail).pointSize, weight: .regular, design: .monospacedDigits), ink: .metaText, in: view.detail)
            view.detail.alignment = .right
            return view
        case .person(let user, let name, let time):
            let portrait = AvatarView(side: CompactListRowVariant.pictureSide, surface: .card)
            portrait.show(person: user, photo: photos[user], from: avatars)
            let view = CompactListRowView(variant: variant, leading: portrait, spoken: row.spoken)
            show(name, font: FabricFont.font(.popoverRow), ink: .bodyText, in: view.title)
            show(time, font: FabricFont.font(.popoverDetail), ink: .metaText, in: view.detail)
            view.detail.alignment = .right
            return view
        case .notice(let text):
            let view = CompactListRowView(variant: variant, role: .notice, spoken: row.spoken)
            show(text, font: FabricFont.font(.popoverDetail), ink: .metaText, in: view.title)
            view.detail.isHidden = true
            return view
        }
    }

    /// Applies a role to one text slot of the reusable body.
    private static func show(_ text: String, font: NSFont, ink: ColourRole, in label: NSTextField) {
        label.stringValue = text
        label.font = font
        label.textColor = FabricColor.color(ink)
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
