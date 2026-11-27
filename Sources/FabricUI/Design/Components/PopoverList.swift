package import AppKit
package import FabricComponents
package import FabricCore

/// Supplies Poll Details with account portraits and the system popover's dismissal. The kit owns its list and title.
package final class PopoverListController: NSViewController {
    /// What the list shows.
    package private(set) var content: PopoverListContent
    /// The status that stands in for the groups.
    private var feedback: AppKitPopoverListView.Feedback?
    /// The shared list or status mounted inside the retained popover.
    private var presented: AppKitPopoverListView?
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
    package var lines: [PopoverListLine] { presented?.lines ?? [] }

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

    /// The current size includes the status when it replaces the groups.
    package var presentationSize: NSSize {
        AppKitPopoverListView.size(rowCounts: content.groups.map { $0.rows.count }, feedbackHeight: feedback?.height)
    }

    /// Replaces the displayed state while the same popover stays mounted.
    package func show(_ content: PopoverListContent, feedback: (view: NSView, height: CGFloat)? = nil) {
        self.content = content
        self.feedback = feedback.map { AppKitPopoverListView.Feedback(view: $0.view, height: $0.height) }
        guard isViewLoaded else { return }
        let hadKeyboard = holdsKeyboard
        releaseAvatars()
        avatarViews.removeAll()
        presented?.removeFromSuperview()
        render(in: view)
        resize?(presentationSize)
        if hadKeyboard {
            takeKeyboard()
        }
    }

    /// The popover opened: its list takes the keyboard (B-109).
    override package func viewDidAppear() {
        super.viewDidAppear()
        takeKeyboard()
    }

    /// Makes the popover's window key with the list as its first responder, so Tab, ⇧Tab and the arrows act inside
    /// Poll Details and Escape closes it. The window under the popover keeps its own first responder, which has the
    /// keyboard again once the popover closes.
    package func takeKeyboard() {
        guard isViewLoaded, let list = presented, let window = FormKit.window(of: view) else { return }
        if window.canBecomeKey, !window.isKeyWindow {
            window.makeKey()
        }
        window.makeFirstResponder(list)
    }

    /// Whether the shown list is its window's first responder.
    private var holdsKeyboard: Bool {
        guard isViewLoaded, let list = presented, let window = FormKit.window(of: view) else { return false }
        return window.firstResponder === list
    }

    /// The opaque card fill under the list: the popover's own material is translucent, and the conversation behind it
    /// showed through the voters' rows (V1N-16).
    package let fill = PopoverListController.opaqueFill()

    /// A card fill that follows its holder's size by its autoresizing mask.
    private static func opaqueFill() -> FormSurfaceView {
        let surface = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
        surface.translatesAutoresizingMaskIntoConstraints = true
        surface.autoresizingMask = [.width, .height]
        return surface
    }

    /// Places the current state in the retained popover root, over its opaque fill.
    override package func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: presentationSize))
        fill.frame = root.bounds
        root.addSubview(fill)
        render(in: root)
        view = root
    }

    /// Binds the account portraits and semantic type to the shared list.
    private func render(in root: NSView) {
        let groups = (feedback == nil ? content.groups : []).map { group in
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
        let list = AppKitPopoverListView(title: content.title, groups: groups, look: look, feedback: feedback)
        // A plain view between the list and this controller ends Escape's trip up the responder chain.
        list.escape = { [weak self] in self?.dismiss?() }
        root.setFrameSize(list.frame.size)
        preferredContentSize = list.frame.size
        root.addSubview(list)
        presented = list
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
