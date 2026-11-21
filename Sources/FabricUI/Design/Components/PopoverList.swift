package import AppKit
internal import FabricComponents
package import FabricCore

/// C66's popover list (owner W14.6), which Poll Details uses [C44]: 300 pt wide and at most 420 pt tall, scrolling past
/// that; a 36 pt title row with the title in 13.5 pt Semibold; then groups 8 pt apart, each a 28 pt header (the group's
/// name in 12.5 pt Semibold, its count trailing in `metaText`) over 28 pt rows of a 20 pt avatar, the name in 13 pt and a
/// trailing detail in 12 pt `metaText`. It is content layer: the system's popover draws the glass. Escape closes it.
///
/// ```swift
/// let list = PopoverListController(content: content, avatars: accountAvatars)
/// presentation.showPollDetails(list, from: anchor)
/// ```
package final class PopoverListController: NSViewController {
    /// The list's width.
    package static let width: CGFloat = 300
    /// The tallest it grows before it scrolls.
    package static let tallest: CGFloat = 420
    /// The title row.
    package static let titleRow: CGFloat = 36
    /// A group's header and a person's row.
    package static let rowHeight = CompactListRowVariant.poll.height
    /// A person's avatar.
    package static let avatarSide = CompactListRowVariant.pictureSide
    /// Between two groups, and under the last.
    package static let groupGap: CGFloat = 8
    /// The leading and trailing inset.
    static let inset: CGFloat = 12

    /// What the list shows.
    package private(set) var content: PopoverListContent
    /// The interim or final state when there are no groups to list.
    private var feedback: (view: NSView, height: CGFloat)?
    /// The popover grows in place as its content changes.
    package var resize: ((NSSize) -> Void)?
    /// The account's media source for the people listed here.
    private weak var avatars: (any RoomAvatarImages)?
    /// The picture views in row order, kept so closing the list ends their subscriptions.
    package private(set) var avatarViews: [AvatarView] = []
    /// Closes the popover.
    package var dismiss: (() -> Void)?
    /// Hears once that the popover closed, however it closed.
    package var onClose: (() -> Void)?
    /// Each line as laid out in the list's scrolling part, top first (tests read them).
    package private(set) var lines: [PopoverListLine] = []

    /// A list of `content`, requesting each person's picture from `avatars`.
    package init(content: PopoverListContent, avatars: (any RoomAvatarImages)? = nil) {
        self.content = content
        self.avatars = avatars
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The height of the groups, with the gap under the last.
    package static func listHeight(of content: PopoverListContent) -> CGFloat {
        content.groups.reduce(0) { height, group in height + rowHeight * CGFloat(1 + group.rows.count) + groupGap }
    }

    /// The popover's size: the title row over the groups, at most `tallest`.
    package static func size(of content: PopoverListContent) -> NSSize {
        NSSize(width: width, height: min(titleRow + listHeight(of: content), tallest))
    }

    /// The current size, including any feedback that replaces the groups.
    package var presentationSize: NSSize {
        var size = Self.size(of: content)
        if let feedback {
            size.height += feedback.height
        }
        return size
    }

    /// Replaces the list or its feedback while keeping the popover anchored.
    package func show(_ content: PopoverListContent, feedback: (view: NSView, height: CGFloat)? = nil) {
        self.content = content
        self.feedback = feedback
        guard isViewLoaded else { return }
        releaseAvatars()
        avatarViews.removeAll()
        lines.removeAll()
        view.subviews.removeAll()
        render(in: view)
        resize?(presentationSize)
    }

    /// The title over the scrolling groups or the current feedback.
    override package func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: presentationSize))
        render(in: root)
        view = root
    }

    /// Builds the current content in the popover's retained root.
    private func render(in root: NSView) {
        let size = presentationSize
        root.setFrameSize(size)
        preferredContentSize = size
        let title = Self.label(content.title, role: .popoverTitle, colour: .bodyText)
        title.frame = NSRect(x: Self.inset, y: size.height - Self.titleRow, width: Self.width - 2 * Self.inset, height: Self.titleRow)
        Self.centre(title, in: title.frame)
        title.setVoiceOverRole(.staticText)
        root.addSubview(title)
        if let feedback {
            feedback.view.frame = CGRect(x: 0, y: 0, width: Self.width, height: feedback.height)
            root.addSubview(feedback.view)
            return
        }
        guard !content.groups.isEmpty else { return }
        let document = PopoverListDocument(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.listHeight(of: content)))
        var y: CGFloat = 0
        for group in content.groups {
            let header = NSRect(x: 0, y: y, width: Self.width, height: Self.rowHeight)
            let count = String(group.count)
            let heading = CompactListRowView(variant: .poll, role: .group, spoken: "\(group.title), \(group.count)")
            Self.show(group.title, role: .popoverGroup, ink: .bodyText, in: heading.title)
            Self.show(count, role: .popoverGroup, ink: .metaText, in: heading.detail)
            heading.frame = header
            document.addSubview(heading)
            lines.append(PopoverListLine(kind: .group(group.title, group.count), frame: header))
            y += Self.rowHeight
            for person in group.rows {
                let row = NSRect(x: 0, y: y, width: Self.width, height: Self.rowHeight)
                let avatar = AvatarView(side: Self.avatarSide, surface: .card)
                let fallback: AvatarContent = (try? UserId(person.user)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown
                avatar.show(fallback, photo: person.photo, from: avatars)
                avatarViews.append(avatar)
                let spoken = [person.name, person.detail].compactMap(\.self).joined(separator: ", ")
                let entry = CompactListRowView(variant: .poll, leading: avatar, spoken: spoken)
                Self.show(person.name, role: .popoverRow, ink: .bodyText, in: entry.title)
                if let detail = person.detail {
                    Self.show(detail, role: .popoverDetail, ink: .metaText, in: entry.detail)
                } else {
                    entry.detail.isHidden = true
                }
                entry.frame = row
                document.addSubview(entry)
                lines.append(PopoverListLine(kind: .person(person.name), frame: row))
                y += Self.rowHeight
            }
            y += Self.groupGap
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.width, height: size.height - Self.titleRow))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        root.addSubview(scroll)
    }

    /// Escape closes the popover.
    override package func cancelOperation(_ sender: Any?) {
        dismiss?()
    }

    /// The popover closed: its owner hears it once.
    override package func viewDidDisappear() {
        super.viewDidDisappear()
        closed()
    }

    /// Tells the owner once that the list closed.
    package func closed() {
        releaseAvatars()
        resize = nil
        let close = onClose
        onClose = nil
        close?()
    }

    /// Ends media interest before replacing or dismissing the rows.
    private func releaseAvatars() {
        for avatar in avatarViews {
            avatar.show(.personNotKnown)
        }
    }

    /// A one-line label of `role` in `colour`.
    private static func label(_ text: String, role: TextRole, colour: ColourRole) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = FabricFont.font(role)
        label.textColor = FabricColor.color(colour)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }

    /// Uses the existing fonts and ink for a label in the compact kit row.
    private static func show(_ text: String, role: TextRole, ink: ColourRole, in label: NSTextField) {
        label.stringValue = text
        label.font = FabricFont.font(role)
        label.textColor = FabricColor.color(ink)
    }

    /// Centres `label`'s one line in `box`.
    private static func centre(_ label: NSTextField, in box: NSRect) {
        label.frame = NSRect(x: box.minX, y: box.midY - 9, width: box.width, height: 18)
    }
}

/// The list's scrolling part, drawn from the top.
private final class PopoverListDocument: NSView {
    /// Drawn from the top.
    override var isFlipped: Bool {
        true
    }
}

/// What a popover list shows.
nonisolated package struct PopoverListContent: Equatable {
    /// The title.
    package let title: String
    /// The groups, top first.
    package let groups: [PopoverListGroup]

    /// A list from its parts.
    package init(title: String, groups: [PopoverListGroup]) {
        self.title = title
        self.groups = groups
    }
}

/// One group of a popover list: its header and its people.
nonisolated package struct PopoverListGroup: Equatable {
    /// The group's name: an answer, or "No Votes".
    package let title: String
    /// The count its header shows.
    package let count: Int
    /// Its people, top first.
    package let rows: [PopoverListRow]

    /// A group from its parts.
    package init(title: String, count: Int, rows: [PopoverListRow]) {
        self.title = title
        self.count = count
        self.rows = rows
    }
}

/// One person of a popover list.
nonisolated package struct PopoverListRow: Equatable {
    /// Their user ID, which picks the default avatar's pair.
    package let user: String
    /// Their name.
    package let name: String
    /// Their picture, which replaces the default avatar once decoded (C28).
    package let photo: MxcUri?
    /// The trailing detail (a time), if any.
    package let detail: String?

    /// A row from its parts.
    package init(user: String, name: String, photo: MxcUri? = nil, detail: String? = nil) {
        self.user = user
        self.name = name
        self.photo = photo
        self.detail = detail
    }
}

/// One line of a laid-out popover list.
nonisolated package struct PopoverListLine: Equatable {
    /// What the line is.
    package enum Kind: Equatable {
        /// A group's header, with its name and count.
        case group(String, Int)
        /// A person's row, with their name.
        case person(String)
    }

    /// What the line is.
    package let kind: Kind
    /// Its frame in the scrolling part.
    package let frame: NSRect
}
