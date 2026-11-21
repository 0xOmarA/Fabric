package import AppKit
package import FabricComponents
package import FabricCore

/// Supplies Poll Details with account portraits and the system popover's dismissal. The kit owns its list and title.
package final class PopoverListController: NSViewController {
    /// What the list shows.
    package let content: PopoverListContent
    /// The account's media source for the people listed here.
    private weak var avatars: (any RoomAvatarImages)?
    /// The picture views in row order, kept so closing the list ends their subscriptions.
    package private(set) var avatarViews: [AvatarView] = []
    /// Closes the popover.
    package var dismiss: (() -> Void)?
    /// Hears once that the popover closed, however it closed.
    package var onClose: (() -> Void)?
    /// Each line as laid out in the list's scrolling part, top first (tests read them).
    package var lines: [PopoverListLine] { (view as? AppKitPopoverListView)?.lines ?? [] }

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

    /// The system popover asks for the size before loading its content view.
    package static func size(of content: PopoverListContent) -> NSSize {
        AppKitPopoverListView.size(rowCounts: content.groups.map { $0.rows.count })
    }

    /// Binds the account portraits and semantic type to the shared list.
    override package func loadView() {
        let groups = content.groups.map { group in
            AppKitPopoverListView.Group(title: group.title, count: group.count, rows: group.rows.map { person in
                let avatar = AvatarView(side: AppKitPopoverListView.avatarSide, surface: .card)
                let fallback: AvatarContent = (try? UserId(person.user)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown
                avatar.show(fallback, photo: person.photo, from: avatars)
                avatarViews.append(avatar)
                return AppKitPopoverListView.Person(name: person.name, detail: person.detail, avatar: avatar)
            })
        }
        let look = AppKitPopoverListView.Look(
            fonts: (FabricFont.font(.popoverTitle), FabricFont.font(.popoverGroup),
                    FabricFont.font(.popoverRow), FabricFont.font(.popoverDetail)),
            body: FabricColor.color(.bodyText), metadata: FabricColor.color(.metaText))
        let list = AppKitPopoverListView(title: content.title, groups: groups, look: look)
        preferredContentSize = list.frame.size
        view = list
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
        for avatar in avatarViews {
            avatar.show(.personNotKnown)
        }
        let close = onClose
        onClose = nil
        close?()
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
