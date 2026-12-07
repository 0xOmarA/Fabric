package import AppKit
package import FabricCore
internal import FabricComponents
internal import FabricPresentation
internal import FabricStrings

/// The space browser (DESIGN.md 3.16.3): a page titled "Conversations in Fabric Design" with the space's topic in the
/// header's second row, the space's children as directory rows under a collapsible group named after the space, and a
/// footer band with Join All while some row offers Join. Each row wears its join rule's glyph and offers what the rule
/// gives: Join, Ask to Join (a popover with the request's message), or the needs-an-invitation caption. Join All asks
/// first, in a card over the page (`JoinAllQuestionCard`): "Finding every room in Engineering…" with Cancel while the
/// space's remaining pages load, then "Join 23 rooms in Engineering?", "People in these rooms will see you join.", the
/// rooms' names in a scrolling list, the rooms that take a request named apart, and Cancel and Join.
///
/// ```swift
/// let page = SpaceBrowserPageController(model: model, space: "Fabric Design", topic: "Everything about the design")
/// ```
package final class SpaceBrowserPageController: NSViewController {
    /// The model.
    package let model: SpaceExplorerModel
    /// The space's name.
    package let spaceName: String
    /// The space's topic or main address, when it has one.
    package let topic: String?
    /// How the page sits.
    package let placement: DirectoryPlacement
    /// Closes the page.
    package var close: (() -> Void)?
    /// Opens a joined child's conversation: Return on its row (3.16.6, a click on the row in 3.16.1); nil while the
    /// window has no way to, and Return on a joined row does nothing.
    package var openJoined: ((RoomId) -> Void)?
    /// Where the rows' photos come from: the account's pictures, as the sidebar's.
    package var avatars: (any RoomAvatarImages)?
    /// The first group's header drawn now (the space's own), a keyboard stop.
    var groupHeaderView: GroupHeaderView? { groupHeaders.first }
    /// The groups' headers drawn now, top to bottom: the space's own, then each subspace's (C-155), each a keyboard stop.
    private(set) var groupHeaders: [GroupHeaderView] = []
    /// The headers and rows drawn now in reading order, which ↑ and ↓ step through (3.16.6).
    private var stepStops: [NSView] = []
    /// The rows drawn, top to bottom: ↑ and ↓ move keyboard focus between the header and them (3.16.6).
    package private(set) var roomRows: [RoomRowView] = []
    /// The stops the page linked last, in a window of its own.
    private var linkedStops: [NSView] = []
    /// The scrolling documents watched so the key-view loop follows their rows (`PageKeyViews.watchDocuments`).
    private var documentWatches: [NotificationObservation] = []
    /// Extra layout passes asked for because the loop was linked over a stop not laid out yet (at most two in a row).
    private var unsizedRelinks = 0
    /// Takes a child out of the space (3.16.5): each row's context menu offers Remove from Space while it is set, which
    /// the window does only for people whose power allows `m.space.child` in the space.
    package var remove: ((SpaceChild) -> Void)? {
        didSet {
            guard isViewLoaded else {
                return
            }
            drawn = nil
            draw(model.state)
        }
    }
    /// Opens the space's Add Conversations picker: set for people whose power allows `m.space.child` in the space, who
    /// then find Add Conversations… in the footer, also when nothing is left to join and when the space is empty (C-156).
    package var addConversations: (() -> Void)? {
        didSet {
            guard isViewLoaded else {
                return
            }
            showFooter(for: model.state.activity, hasJoinableRooms: !model.joinable.isEmpty)
        }
    }
    /// Add Conversations… in the footer, while `addConversations` is set.
    package private(set) var addConversationsButton: FormButton?
    /// Whether the footer band shows.
    package var footerShows: Bool { !band.isHidden }
    /// Shows Ask to Join's popover under a row's button; tests replace it to hold the popover instead.
    package var showAsk: (AskToJoinPopoverController, NSView) -> Void = { content, anchor in FormPopovers.show(content, from: anchor) }
    /// The groups' column.
    private let column = FormKit.column([], spacing: SpaceBrowserLayout.groupGap)
    /// The footer band.
    private let band = FormSurfaceView(fill: .cardBackground, edge: nil, radius: SpaceBrowserLayout.flatRadius)
    /// Join All.
    private let joinAll = FormKit.dialogButton(FormsCopy.joinAll, style: .green)
    /// The count of rooms still being joined from the confirmed list.
    private let joiningCaption = FormKit.label("", font: FormKit.metaFont, ink: .metaText)
    /// The footer's progress state, seated in the action's existing slot.
    private lazy var joiningProgress = AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: joiningCaption)
    /// The groups collapsed, by the space each lists.
    private var collapsed: Set<RoomId> = []
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: SpaceExplorerState?
    /// The rows' and the group header's one hover (3.16.3: the directory's rows, and [C33]'s pill on the header).
    package let hover = RoomRowsHover(container: .spaceBrowser)
    /// The header's second row: the space's topic, or its main address when it has no topic.
    private let subtitle = FormKit.label("", font: FormKit.metaFont, ink: .metaText)
    /// Join All's question over the page while it is asked or its pages load.
    package private(set) var question: JoinAllQuestionCard?
    /// The keyboard and accessibility scope while the question covers the page.
    private var questionFocus: FormQuestionFocus?
    /// Whether the question holds the keyboard and the page's accessibility.
    package var questionHoldsFocus: Bool { questionFocus != nil }
    /// The responder before Join All disabled the page action.
    private weak var focusBeforeQuestion: NSResponder?
    /// The dimmed page behind the question.
    private var scrim: ModalScrimView?

    /// A page browsing `model`'s space named `spaceName` with `topic`.
    package init(model: SpaceExplorerModel, spaceName: String, topic: String?, placement: DirectoryPlacement = .page) {
        self.model = model
        self.spaceName = spaceName
        self.topic = topic
        self.placement = placement
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header, the scrolling groups and the footer band.
    override package func loadView() {
        let root = FormSurfaceView(fill: .cardBackground, edge: nil, radius: SpaceBrowserLayout.flatRadius)
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(spaceName.isEmpty ? FormsCopy.conversationsTitle : FormsCopy.conversationsIn(spaceName))
        root.translatesAutoresizingMaskIntoConstraints = placement == .page
        joinAll.target = self
        joinAll.action = #selector(joinAllPressed)
        let size: CGSize? = if case .window(let size) = placement { size } else { nil }
        joiningProgress.isHidden = true
        let add = FormKit.dialogButton(L10n.detailsAddConversations(), style: .outlined)
        add.target = self
        add.action = #selector(addConversationsPressed)
        add.isHidden = true
        addConversationsButton = add
        let footer = FormKit.row([add, FormKit.row([joinAll, joiningProgress], spacing: 0)], spacing: SpaceBrowserLayout.footerActionGap)
        let scroll = SpaceBrowserLayout.install(
            in: root, header: makeHeader(), column: column, band: band, rule: HairlineView(), action: footer, windowSize: size)
        hover.follow(scroll)
        view = root
    }

    /// Follows the model, and as a page loads the first page (in a sheet of its own its presenter loads it).
    override package func viewDidLoad() {
        super.viewDidLoad()
        follower = FormFollower(host: view) { [weak self] in
            guard let self else {
                return
            }
            self.draw(self.model.state)
        }
        follower?.update()
        if placement == .page, case .idle = model.state.activity {
            model.load()
        }
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// Decides the rows' hover again for the laid-out rows and, in a window of its own, links the key-view loop over
    /// the views the page now draws.
    override package func viewDidLayout() {
        super.viewDidLayout()
        hover.laidOut()
        if let question, questionFocus == nil {
            focusQuestion(question)
        }
        if placement != .page {
            if documentWatches.isEmpty {
                documentWatches = PageKeyViews.watchDocuments(in: view) { [weak self] in self?.view.needsLayout = true }
            }
            linkedStops = PageKeyViews.link(view, replacing: linkedStops)
            // A row built in this pass may not have its frame yet; its place in reading order comes from the next pass.
            if linkedStops.contains(where: { $0.frame.isEmpty }), unsizedRelinks < 2 {
                unsizedRelinks += 1
                view.needsLayout = true
            } else {
                unsizedRelinks = 0
            }
        }
    }

    /// ↑ or ↓ from the group header or a row: between the header and the rows, top to bottom.
    private func step(_ step: RowStep, from view: NSView) -> Bool {
        let stops = stepStops
        guard let index = stops.firstIndex(where: { $0 === view }), let window = FormKit.window(of: self.view) else {
            return false
        }
        let next = step == .down ? index + 1 : index - 1
        guard stops.indices.contains(next) else {
            return false
        }
        stops[next].scrollToVisible(stops[next].bounds)
        return window.makeFirstResponder(stops[next])
    }

    /// The header's second row: the topic, else the space's main address, else nothing (DESIGN.md 3.16.3).
    package static func secondRow(topic: String?, address: String?) -> String {
        if let topic, !topic.isEmpty {
            return topic
        }
        return address ?? ""
    }

    /// The header's close button, the page's first keyboard stop.
    private let closeButton = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)

    /// The first keyboard stop in the page.
    package var keyboardTarget: NSView { closeButton }

    /// Moves keyboard focus to the page.
    package func focus() {
        _ = view
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
    }

    /// The 78 pt header: the title and the close button, then the topic or the address.
    private func makeHeader() -> NSView {
        let header = FormSurfaceView(fill: nil, edge: nil, radius: SpaceBrowserLayout.flatRadius)
        let title = FormKit.label(spaceName.isEmpty ? FormsCopy.conversationsTitle : FormsCopy.conversationsIn(spaceName), font: FabricFont.font(.headerTitle), ink: .nameText)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        subtitle.stringValue = Self.secondRow(topic: topic, address: model.spaceAddress)
        SpaceBrowserLayout.installHeader(in: header, title: title, subtitle: subtitle, close: closeButton, rule: HairlineView())
        return header
    }

    /// Draws `state`: the group of rows, skeletons, the empty state or a notice, and the footer.
    private func draw(_ state: SpaceExplorerState) {
        subtitle.stringValue = Self.secondRow(topic: topic, address: model.spaceAddress)
        guard state != drawn else {
            return
        }
        drawn = state
        // Taken before the old rows leave the window, which hands their focus to the window.
        let keyFocus = RoomRowsKeyFocus(holder: roomRows, in: view)
        defer { keyFocus.restore(on: roomRows) }
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []
        var hoverable: [any RoomRowsHoverable] = []
        defer { hover.show(hoverable) }
        groupHeaders = []
        stepStops = []
        roomRows = []
        let joinable = model.joinable
        if state.activity == .loading && state.children.isEmpty {
            views.append(DirectoryPageController.container(rows: (0..<6).map { _ in makeDirectoryLoadingRow() }))
        } else if state.children.isEmpty, state.notice == nil {
            let empty = SpaceBrowserLayout.empty([
                FormKit.label(FormsCopy.noConversations, font: FabricFont.font(.emptyTitle), ink: .bodyText),
                FormKit.label(
                    spaceName.isEmpty ? FormsCopy.conversationsAddedHere : FormsCopy.conversationsAddedTo(spaceName), font: FabricFont.font(.emptyBody),
                    ink: .metaText),
            ])
            views.append(empty)
        } else if !state.children.isEmpty {
            let groups = SpaceBrowserGroup.groups(of: state.children, in: model.space, named: spaceName.isEmpty ? FormsCopy.conversationsTitle : spaceName)
            for (index, group) in groups.enumerated() {
                let header = groupHeader(group.title, for: group.space)
                views.append(header)
                hoverable.append(header)
                groupHeaders.append(header)
                stepStops.append(header)
                header.onStep = { [weak self, weak header] down in
                    guard let self, let header else {
                        return false
                    }
                    return self.step(down ? .down : .up, from: header)
                }
                guard !collapsed.contains(group.space) else {
                    continue
                }
                let roomRows = group.children.map { row($0, state: state) }
                hoverable += roomRows
                self.roomRows += roomRows
                stepStops += roomRows
                for row in roomRows {
                    row.onStep = { [weak self, weak row] step in
                        guard let self, let row else {
                            return false
                        }
                        return self.step(step, from: row)
                    }
                }
                var rows: [NSView] = roomRows
                if state.activity == .loading, !state.rereadsShownRows, index == groups.count - 1 {
                    rows += (0..<3).map { _ in makeDirectoryLoadingRow() }
                }
                views.append(DirectoryPageController.container(rows: rows))
            }
            if state.hasMore, state.activity == .idle {
                views.append(loadMoreButton())
            }
        }
        if let notice = state.notice {
            views.append(FormWeatherLine(RoomCopy.notice(notice), symbol: Self.mark(of: notice)))
        }
        for item in views {
            column.addArrangedSubview(item)
            if !(item is FormWeatherLine) {
                item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
        showFooter(for: state.rereadsShownRows ? .idle : state.activity, hasJoinableRooms: !joinable.isEmpty)
        showQuestion(state.activity)
    }

    /// Replaces the footer action with the count while the confirmed list is being joined.
    private func showFooter(for activity: SpaceExplorerActivity, hasJoinableRooms: Bool) {
        if case .joiningAll(let remaining) = activity {
            joiningCaption.stringValue = FormsCopy.joiningRooms(remaining: remaining)
            joiningProgress.isHidden = false
            let window = FormKit.window(of: view)
            let focused = window?.firstResponder === joinAll
            joinAll.isEnabled = false
            if focused { window?.selectKeyView(following: joinAll) }
            joinAll.isHidden = true
            band.isHidden = false
        } else {
            joiningProgress.isHidden = true
            // Join All shows only while a row offers Join; Add Conversations… whenever the reader may add (C-156).
            joinAll.isHidden = !hasJoinableRooms && addConversations != nil
            joinAll.isEnabled = hasJoinableRooms && activity == .idle
            band.isHidden = !hasJoinableRooms && addConversations == nil
        }
        addConversationsButton?.isHidden = addConversations == nil
    }

    /// Shows Join All's card over the page while its pages load or it asks, and takes it down otherwise.
    private func showQuestion(_ activity: SpaceExplorerActivity) {
        let stage: JoinAllQuestionCard.Stage? =
            switch activity {
            case .findingAll: .finding
            case .asking(let question): .asking(question)
            case .idle, .loading, .joining, .joiningAll: nil
            }
        guard question?.stage != stage else {
            return
        }
        scrim?.removeFromSuperview()
        scrim = nil
        question = nil
        guard let stage else {
            endQuestionFocus()
            return
        }
        let cover = ModalScrimView()
        cover.onClick = { [weak self] in self?.model.cancelJoinAll() }
        let card = JoinAllQuestionCard(stage: stage, spaceName: spaceName)
        card.onCancel = { [weak self] in self?.model.cancelJoinAll() }
        card.onJoin = { [weak self] in self?.model.confirmJoinAll() }
        SpaceJoinAllLayout.present(card: card, on: cover, in: view)
        scrim = cover
        question = card
        focusQuestion(card)
    }

    /// Takes the keyboard and exposes only the current question while the scrim is present.
    private func focusQuestion(_ card: JoinAllQuestionCard) {
        if questionFocus == nil, let window = FormKit.window(of: view) {
            questionFocus = FormQuestionFocus(page: view, window: window, previous: focusBeforeQuestion, questionKey: { event in
                if ShellWindow.isEscape(event) { return .dismiss }
                return ShellWindow.tabDirection(of: event) == nil ? nil : .advance
            }) { [weak self] in
                self?.model.cancelJoinAll()
            }
        }
        guard let questionFocus else { return }
        questionFocus.present(card, cancel: card.cancelButton, confirm: card.joinButton)
        AccessibilityNotificationIsland.post(.created, for: card)
    }

    /// Routes Tab (moves between the question's buttons) or Escape (cancels it); false when no question holds focus.
    @discardableResult
    package func routeQuestionKey(escape: Bool) -> Bool {
        questionFocus?.route(escape ? .dismiss : .advance) ?? false
    }

    /// Restores the page after a question goes away or the user leaves this surface.
    private func endQuestionFocus() {
        questionFocus?.end()
        questionFocus = nil
        focusBeforeQuestion = nil
    }

    /// The question must stop capturing keys when the page leaves the window's active content.
    override package func viewDidDisappear() {
        super.viewDidDisappear()
        endQuestionFocus()
    }

    /// Load More, centred under the group while the space has further pages (3.16.3).
    private func loadMoreButton() -> NSView {
        let more = FormKit.button(FormsCopy.loadMore, style: .outlined)
        more.target = self
        more.action = #selector(loadMorePressed)
        return SpaceBrowserLayout.centeredAction(more)
    }

    /// Load More was pressed: the next page of the hierarchy.
    @objc private func loadMorePressed() {
        model.loadMore()
    }

    /// A group's header ([C33]): a 9.5 pt chevron and the name of the space it lists in 13 pt Semibold, 28 pt; a click
    /// collapses that group alone.
    private func groupHeader(_ title: String, for space: RoomId) -> GroupHeaderView {
        let isCollapsed = collapsed.contains(space)
        let chevron = FormKit.symbol(isCollapsed ? .chevronRight : .chevronDown, size: SpaceBrowserLayout.chevronSize, weight: .semibold, ink: .metaText)
        let label = FormKit.label(title, font: FabricFont.font(size: SpaceBrowserLayout.groupTitleSize, weight: .semibold, design: .standard), ink: .bodyText)
        let row = FormKit.row([chevron, label], spacing: SpaceBrowserLayout.disclosureGap)
        let button = GroupHeaderView(row: row, title: title, collapsed: isCollapsed)
        button.onClick = { [weak self, weak button] in
            guard let self else {
                return
            }
            // The header is drawn anew: keyboard focus that was on it stays on the new one.
            let window = FormKit.window(of: self.view)
            let focused = button != nil && window?.firstResponder === button
            let index = self.groupHeaders.firstIndex { $0 === button }
            if !self.collapsed.insert(space).inserted {
                self.collapsed.remove(space)
            }
            self.drawn = nil
            self.draw(self.model.state)
            if focused, let index, self.groupHeaders.indices.contains(index) {
                window?.makeFirstResponder(self.groupHeaders[index])
            }
        }
        return button
    }

    /// The row of `child`: its join rule's glyph, and Join, Ask to Join, "Request sent", "Will be joined shortly" or the
    /// needs-an-invitation caption as its rule and its join give.
    private func row(_ child: SpaceChild, state: SpaceExplorerState) -> RoomRowView {
        let joined = child.joined || state.joined.contains(child.id)
        var trailing: [NSView] = []
        var lit: [FormButton] = []
        var caption: String?
        if state.activity == .joining(child.id) {
            let spinner = SlackSpinnerView()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            trailing.append(spinner)
        } else if state.knocked.contains(child.id) || (child.knocked && !joined) {
            caption = FormsCopy.requestSent
        } else if state.queued.contains(child.id), !joined {
            // A join the server has not answered yet is never drawn as Joined (C-153).
            caption = FormsCopy.joinQueued
        } else if !joined {
            switch child.offer(in: model.space) {
            case .join: lit.append(button(FormsCopy.join, for: child, action: #selector(joinPressed(_:))))
            case .askToJoin: lit.append(button(FormsCopy.askToJoin, for: child, action: #selector(askPressed(_:))))
            case .needsInvitation: caption = FormsCopy.needsInvitation
            case .membersOnly(let name): caption = FormsCopy.membersOnly(name?.revealForDisplay())
            }
        }
        if case .joiningAll = state.activity {
            lit.forEach { $0.isEnabled = false }
        }
        // Named and pictured as the sidebar names and pictures the conversation; never by its room ID.
        let name = child.name?.revealForDisplay() ?? L10n.roomTitleUnnamed()
        let picture = child.face.map { AvatarContent.conversation(face: $0, roomID: child.id.rawValue, title: name) }
        let row = RoomRowView(
            RoomRowContent(
                id: child.id.rawValue, name: name, glyph: JoinRuleGlyph.of(child.joinRule), memberCount: child.memberCount,
                topic: child.topic?.revealForDisplay(), joined: joined, caption: caption, trailing: trailing + lit, litWithRow: lit,
                picture: picture, photo: child.photo, avatars: avatars))
        // Return on a joined child's row opens its conversation (3.16.6); on any other row it does nothing.
        if joined, let open = openJoined {
            let id = child.id
            row.onActivate = { open(id) }
        }
        if remove != nil {
            let menu = NSMenu()
            let item = NSMenuItem(title: L10n.spaceRemoveFromSpace(), action: #selector(removePressed(_:)), keyEquivalent: "")
            item.representedObject = child
            item.target = self
            menu.addItem(item)
            row.menu = menu
        }
        return row
    }

    /// The mark of `notice`'s line: a check mark for a Join All that joined, or queued, every room it asked for, the
    /// warning triangle for anything else (N28M-2: "Joined 5 rooms." under a triangle read as a failure).
    static func mark(of notice: SpaceExplorerNotice) -> SymbolName {
        guard case .joinedAll(let report) = notice, report.failed.isEmpty, report.unfinished.isEmpty else {
            return .exclamationmarkTriangle
        }
        return .checkmark
    }

    /// A row's Remove from Space was chosen.
    @objc private func removePressed(_ sender: NSMenuItem) {
        if let child = sender.representedObject as? SpaceChild {
            remove?(child)
        }
    }

    /// A 28 pt outlined row button titled `title` for `child`, sending `action`.
    private func button(_ title: String, for child: SpaceChild, action: Selector) -> FormButton {
        let button = FormButton(title: title, style: .outlined)
        button.activatesFocusedReturn = true
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: SpaceBrowserLayout.rowHeight).isActive = true
        button.cell?.representedObject = child
        button.target = self
        button.action = action
        return button
    }

    /// A row's Join was pressed.
    @objc private func joinPressed(_ sender: FormButton) {
        if let child = sender.cell?.representedObject as? SpaceChild {
            model.join(child)
        }
    }

    /// A row's Ask to Join was pressed: its popover sends the request with the message typed there.
    @objc private func askPressed(_ sender: FormButton) {
        guard let child = sender.cell?.representedObject as? SpaceChild else {
            return
        }
        showAsk(AskToJoinPopoverController { [weak self] message in self?.model.knock(child, message: message) }, sender)
    }

    /// Add Conversations… was pressed.
    @objc private func addConversationsPressed() {
        addConversations?()
    }

    /// Join All was pressed.
    @objc private func joinAllPressed() {
        focusBeforeQuestion = FormKit.window(of: view)?.firstResponder
        model.joinAll()
    }

    /// The close button was pressed.
    @objc private func closePressed() {
        close?()
    }

    /// Escape cancels Join All's question while it shows, and closes the page otherwise.
    override package func cancelOperation(_ sender: Any?) {
        guard question == nil else {
            model.cancelJoinAll()
            return
        }
        close?()
    }
}

/// Connects the group's disclosure to the page's coordinated pointer and hover tracker.
final class GroupHeaderView: SpaceGroupDisclosure, RoomRowsHoverable {
    /// The group's identity in the page's tracker.
    let hoverElement: RoomRowsHover.Element
    /// The pointer over an actionable header.
    let pointerHand = PointerHand()

    /// Displays a group and connects its tracked pointer.
    init(row: NSView, title: String, collapsed: Bool) {
        hoverElement = .group(title)
        super.init(
            title: title, row: row, collapsed: collapsed, focusRing: KeyFocusRingView(radius: SpaceBrowserLayout.groupRadius),
            hoverInk: { FabricColor.resolved(.rowHover, in: DesignAppearance($0)).color },
            pressedInk: { ContentButtonLook.fill(of: .plain, in: .pressed, appearance: DesignAppearance($0)) })
        pointerHand.install(on: self) { [weak self] in self?.onClick != nil }
    }

    /// Disclosure headers are built in code.
    required init?(coder: NSCoder) { nil }

    /// Records the changed hover with the rest of the directory rows.
    override func showHover(_ on: Bool) {
        if isHovered != on { HoverWork.lookChanges += 1 }
        super.showHover(on)
    }
}

/// Join All's card over the space browser (the lead's decision on the third audit's SB1): while the space's remaining
/// pages load, "Finding every room in Engineering…" with a spinner and Cancel; then "Join 23 rooms in Engineering?",
/// "People in these rooms will see you join.", the rooms' names in a list that scrolls past eight, the rooms that take a
/// request named apart ("Not joined: these take a request to join"), and Cancel and Join. Slack's confirm dialog: a
/// `menuCardFill` card with 8 pt corners, the title in Lato Black 22, the body in Lato 15, and the footer buttons.
package final class JoinAllQuestionCard: FormSurfaceView {
    /// What the card shows.
    package enum Stage: Equatable {
        /// The space's remaining pages load; nothing is joined.
        case finding
        /// The question, with the rooms Join would join.
        case asking(JoinAllQuestion)
    }

    /// The card's width.
    package static var width: CGFloat { SpaceJoinAllLayout.width }
    /// The names list's tallest height before it scrolls: eight rows.
    package static var listHeight: CGFloat { SpaceJoinAllLayout.listHeight }

    /// What the card shows.
    package let stage: Stage
    /// Cancel.
    package let cancelButton = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
    /// Join, while the question is asked.
    package private(set) var joinButton: FormButton?
    /// The scrolling list of the names Join would join.
    package private(set) var list: NSScrollView?
    /// The question, while it is asked.
    package private(set) var titleLabel: NSTextField?
    /// The names the list shows, in its order.
    package private(set) var names: [String] = []
    /// The names of the rooms that take a request, which Join All leaves.
    package private(set) var askingNames: [String] = []
    /// Hears Cancel.
    var onCancel: () -> Void = {}
    /// Hears Join.
    var onJoin: () -> Void = {}

    /// A card of `stage` for the space named `spaceName`.
    init(stage: Stage, spaceName: String) {
        self.stage = stage
        super.init(fill: .menuCardFill, edge: nil, radius: SpaceJoinAllLayout.radius)
        var parts: [NSView] = []
        let title: String
        switch stage {
        case .finding:
            title = FormsCopy.findingEveryRoom(spaceName)
            let spinner = SlackSpinnerView()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            parts.append(AppKitFormLayout.submissionProgress(indicator: spinner, sentence: FormKit.label(title, font: Self.bodyFont, ink: .bodyText, lines: 2)))
            parts.append(FormKit.label(FormsCopy.findingJoinsNothing, font: Self.bodyFont, ink: .metaText, lines: 2))
        case .asking(let question):
            title = FormsCopy.joinAllQuestion(count: question.rooms.count, space: spaceName)
            names = question.rooms.map(SpaceExplorerModel.name(of:))
            askingNames = question.asking.map(SpaceExplorerModel.name(of:))
            let heading = FormKit.label(title, font: Self.titleFont, ink: .bodyText, lines: 2)
            // A space name that runs past two lines ends in "…", never in a cut that reads as a finished sentence (A104).
            heading.cell?.truncatesLastVisibleLine = true
            titleLabel = heading
            parts.append(heading)
            parts.append(FormKit.label(FormsCopy.joinAllSeen, font: Self.bodyFont, ink: .bodyText, lines: 2))
            let list = SpaceJoinAllLayout.list(names.map { FormKit.label($0, font: Self.bodyFont, ink: .bodyText) }, label: FormsCopy.joinAllListLabel)
            self.list = list
            parts.append(list)
            if !askingNames.isEmpty {
                parts.append(FormKit.label(FormsCopy.joinAllLeavesAsking(askingNames), font: Self.bodyFont, ink: .metaText, lines: 4))
            }
        }
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        var buttons: [NSView] = [cancelButton]
        if case .asking = stage {
            let join = FormKit.dialogButton(FormsCopy.join, style: .green)
            join.target = self
            join.action = #selector(joinPressed)
            joinButton = join
            buttons.append(join)
        }
        SpaceJoinAllLayout.install(in: self, content: parts, actions: buttons, title: title)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The title's font: Lato Black 22, as Slack's confirm dialogs.
    static var titleFont: NSFont { FabricFont.font(size: SpaceJoinAllLayout.titleSize, weight: .black, design: .standard) }
    /// The body's font: Lato 15.
    static var bodyFont: NSFont { FabricFont.font(size: SpaceJoinAllLayout.bodySize, weight: .regular, design: .standard) }

    /// The card takes its own clicks, so a click on it never reaches the scrim.
    override package func mouseDown(with event: NSEvent) {}

    /// Cancel was pressed.
    @objc private func cancelPressed() {
        onCancel()
    }

    /// Join was pressed.
    @objc private func joinPressed() {
        onJoin()
    }
}

/// A group of the space browser: the space's own children, or a subspace's (C-155).
struct SpaceBrowserGroup: Equatable {
    /// The space whose children the group lists.
    let space: RoomId
    /// The group's name: the space's, or the subspace's after the names of the subspaces above it ("Research › Papers").
    let title: String
    /// Its children in the walk's order.
    let children: [SpaceChild]

    /// The groups of `children` below `space` (named `name`): the space's own children first, then each subspace's in
    /// the order the walk reaches it. A child whose parent is not a subspace listed here sits in the space's own group.
    static func groups(of children: [SpaceChild], in space: RoomId, named name: String) -> [SpaceBrowserGroup] {
        let subspaces = Dictionary(children.filter(\.isSpace).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [RoomId] = [space]
        var members: [RoomId: [SpaceChild]] = [space: []]
        for child in children {
            let key = child.parent.flatMap { subspaces[$0] != nil && $0 != child.id ? $0 : nil } ?? space
            if members[key] == nil {
                order.append(key)
                members[key] = []
            }
            members[key, default: []].append(child)
        }
        return order.compactMap { key in
            guard let listed = members[key], key == space || !listed.isEmpty else {
                return nil
            }
            return SpaceBrowserGroup(space: key, title: key == space ? name : path(of: key, in: subspaces, below: space), children: listed)
        }
    }

    /// The names of `subspace` and the subspaces above it, outermost first, joined by " › ".
    private static func path(of subspace: RoomId, in subspaces: [RoomId: SpaceChild], below space: RoomId) -> String {
        var names: [String] = []
        var seen: Set<RoomId> = []
        var current: RoomId? = subspace
        while let id = current, id != space, let child = subspaces[id], seen.insert(id).inserted {
            names.insert(child.name?.revealForDisplay() ?? L10n.roomTitleUnnamed(), at: 0)
            current = child.parent
        }
        return names.joined(separator: " › ")
    }
}
