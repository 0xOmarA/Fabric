package import AppKit
internal import FabricCore
internal import FabricStrings

/// The space browser (DESIGN.md 3.16.3): a page titled "Conversations in Fabric Design" with the space's topic in the
/// header's second row, the space's children as directory rows under a collapsible group named after the space, and a
/// footer band with Join All while some row offers Join. Each row wears its join rule's glyph and offers what the rule
/// gives: Join, Ask to Join (a popover with the request's message), or the needs-an-invitation caption.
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
    /// Shows Ask to Join's popover under a row's button; tests replace it to hold the popover instead.
    package var showAsk: (AskToJoinPopoverController, NSView) -> Void = { content, anchor in FormPopovers.show(content, from: anchor) }
    /// The groups' column.
    private let column = FormKit.column([], spacing: 12)
    /// The footer band.
    private let band = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
    /// Join All.
    private let joinAll = FormKit.dialogButton(FormsCopy.joinAll, style: .green)
    /// Whether the group is collapsed.
    private var collapsed = false
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: SpaceExplorerState?
    /// The rows' and the group header's one hover (3.16.3: the directory's rows, and [C33]'s pill on the header).
    package let hover = RoomRowsHover(container: .spaceBrowser)
    /// The header's second row: the space's topic, or its main address when it has no topic.
    private let subtitle = FormKit.label("", font: FormKit.metaFont, ink: .metaText)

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
        let root = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
        root.translatesAutoresizingMaskIntoConstraints = placement == .page
        let header = makeHeader()
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = SpaceDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(column)
        let rule = HairlineView()
        joinAll.target = self
        joinAll.action = #selector(joinAllPressed)
        band.addSubview(rule)
        band.addSubview(joinAll)
        for view in [header, scroll, band] as [NSView] {
            root.addSubview(view)
        }
        let clip = scroll.contentView
        hover.follow(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: band.topAnchor),
            band.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            band.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            band.heightAnchor.constraint(equalToConstant: 56),
            rule.topAnchor.constraint(equalTo: band.topAnchor),
            rule.leadingAnchor.constraint(equalTo: band.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: band.trailingAnchor),
            joinAll.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            joinAll.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
            column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 20),
        ])
        let wide = column.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        wide.isActive = true
        if case .window(let size) = placement {
            root.widthAnchor.constraint(equalToConstant: size.width).isActive = true
            root.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        }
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
        if placement == .page, case .idle = model.state.activity, model.state.children.isEmpty {
            model.load()
        }
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// Decides the rows' hover again for the laid-out rows.
    override package func viewDidLayout() {
        super.viewDidLayout()
        hover.laidOut()
    }

    /// The header's second row: the topic, else the space's main address, else nothing (DESIGN.md 3.16.3).
    package static func secondRow(topic: String?, address: String?) -> String {
        if let topic, !topic.isEmpty {
            return topic
        }
        return address ?? ""
    }

    /// The 78 pt header: the title and the close button, then the topic or the address.
    private func makeHeader() -> NSView {
        let header = FormSurfaceView(fill: nil, edge: nil, radius: 0)
        let title = FormKit.label(spaceName.isEmpty ? FormsCopy.conversationsTitle : FormsCopy.conversationsIn(spaceName), font: FabricFont.font(.headerTitle), ink: .nameText)
        let closeButton = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        subtitle.stringValue = Self.secondRow(topic: topic, address: model.spaceAddress)
        let rule = HairlineView()
        for view in [title, closeButton, subtitle, rule] as [NSView] {
            header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 78),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            title.centerYAnchor.constraint(equalTo: header.topAnchor, constant: 22),
            title.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
            closeButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -20),
            subtitle.centerYAnchor.constraint(equalTo: header.topAnchor, constant: 61),
            rule.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ])
        return header
    }

    /// Draws `state`: the group of rows, skeletons, the empty state or a notice, and the footer.
    private func draw(_ state: SpaceExplorerState) {
        subtitle.stringValue = Self.secondRow(topic: topic, address: model.spaceAddress)
        guard state != drawn else {
            return
        }
        drawn = state
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []
        var hoverable: [any RoomRowsHoverable] = []
        defer { hover.show(hoverable) }
        let joinable = model.joinable
        if state.activity == .loading && state.children.isEmpty {
            views.append(DirectoryPageController.container(rows: (0..<6).map { _ in SkeletonRowView() }))
        } else if state.children.isEmpty, state.notice == nil {
            let empty = FormKit.column(
                [
                    FormKit.label(FormsCopy.noConversations, font: FabricFont.font(.emptyTitle), ink: .bodyText),
                    FormKit.label(
                        spaceName.isEmpty ? FormsCopy.conversationsAddedHere : FormsCopy.conversationsAddedTo(spaceName), font: FabricFont.font(.emptyBody),
                        ink: .metaText),
                ], spacing: 4)
            empty.alignment = .centerX
            empty.edgeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0)
            views.append(empty)
        } else if !state.children.isEmpty {
            let header = groupHeader(spaceName.isEmpty ? FormsCopy.conversationsTitle : spaceName, count: state.children.count)
            views.append(header)
            hoverable.append(header)
            if !collapsed {
                let roomRows = state.children.map { row($0, state: state) }
                hoverable += roomRows
                var rows: [NSView] = roomRows
                if state.activity == .loading {
                    rows += (0..<3).map { _ in SkeletonRowView() }
                }
                views.append(DirectoryPageController.container(rows: rows))
                if state.hasMore, state.activity == .idle {
                    views.append(loadMoreButton())
                }
            }
        }
        if let notice = state.notice {
            views.append(FormWeatherLine(RoomCopy.notice(notice)))
        }
        for item in views {
            column.addArrangedSubview(item)
            if !(item is FormWeatherLine) {
                item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
        band.isHidden = joinable.isEmpty
        joinAll.isEnabled = !joinable.isEmpty && state.activity == .idle
    }

    /// Load More, centred under the group while the space has further pages (3.16.3).
    private func loadMoreButton() -> NSView {
        let more = FormKit.button(FormsCopy.loadMore, style: .outlined)
        more.target = self
        more.action = #selector(loadMorePressed)
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(more)
        NSLayoutConstraint.activate([
            more.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            more.topAnchor.constraint(equalTo: holder.topAnchor),
            more.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        return holder
    }

    /// Load More was pressed: the next page of the hierarchy.
    @objc private func loadMorePressed() {
        model.loadMore()
    }

    /// The group's header ([C33]): a 9.5 pt chevron and the space's name in 13 pt Semibold, 28 pt; a click collapses it.
    private func groupHeader(_ title: String, count: Int) -> GroupHeaderView {
        let chevron = FormKit.symbol(collapsed ? .chevronRight : .chevronDown, size: 9.5, weight: .semibold, ink: .metaText)
        let label = FormKit.label(title, font: FabricFont.font(size: 13, weight: .semibold, design: .standard), ink: .bodyText)
        let row = FormKit.row([chevron, label], spacing: 6)
        let button = GroupHeaderView(row: row, title: title)
        button.onClick = { [weak self] in
            guard let self else {
                return
            }
            self.collapsed.toggle()
            self.drawn = nil
            self.draw(self.model.state)
        }
        button.setAccessibilityLabel("\(title), \(collapsed ? "collapsed" : "expanded")")
        return button
    }

    /// The row of `child`: its join rule's glyph, and Join, Ask to Join, "Request sent" or the needs-an-invitation
    /// caption as its rule gives.
    private func row(_ child: SpaceChild, state: SpaceExplorerState) -> RoomRowView {
        let joined = child.joined || state.joined.contains(child.id)
        var trailing: [NSView] = []
        var lit: [FormButton] = []
        var caption: String?
        if state.activity == .joining(child.id) {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.translatesAutoresizingMaskIntoConstraints = false
            trailing.append(spinner)
        } else if state.knocked.contains(child.id) || (child.knocked && !joined) {
            caption = FormsCopy.requestSent
        } else if !joined {
            switch child.offer(in: model.space) {
            case .join: lit.append(button(FormsCopy.join, for: child, action: #selector(joinPressed(_:))))
            case .askToJoin: lit.append(button(FormsCopy.askToJoin, for: child, action: #selector(askPressed(_:))))
            case .needsInvitation: caption = FormsCopy.needsInvitation
            case .membersOnly(let name): caption = FormsCopy.membersOnly(name?.revealForDisplay())
            }
        }
        let name = child.name?.revealForDisplay() ?? child.id.rawValue
        let row = RoomRowView(
            RoomRowContent(
                id: child.id.rawValue, name: name, glyph: JoinRuleGlyph.of(child.joinRule), memberCount: child.memberCount,
                topic: child.topic?.revealForDisplay(), joined: joined, caption: caption, trailing: trailing + lit, litWithRow: lit))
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

    /// A row's Remove from Space was chosen.
    @objc private func removePressed(_ sender: NSMenuItem) {
        if let child = sender.representedObject as? SpaceChild {
            remove?(child)
        }
    }

    /// A 28 pt outlined row button titled `title` for `child`, sending `action`.
    private func button(_ title: String, for child: SpaceChild, action: Selector) -> SpaceRowButton {
        let button = SpaceRowButton(title: title, style: .outlined)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        button.child = child
        button.target = self
        button.action = action
        return button
    }

    /// A row's Join was pressed.
    @objc private func joinPressed(_ sender: SpaceRowButton) {
        if let child = sender.child {
            model.join(child)
        }
    }

    /// A row's Ask to Join was pressed: its popover sends the request with the message typed there.
    @objc private func askPressed(_ sender: SpaceRowButton) {
        guard let child = sender.child else {
            return
        }
        showAsk(AskToJoinPopoverController { [weak self] message in self?.model.knock(child, message: message) }, sender)
    }

    /// Join All was pressed.
    @objc private func joinAllPressed() {
        model.joinAll()
    }

    /// The close button was pressed.
    @objc private func closePressed() {
        close?()
    }

    /// Escape closes the page.
    override package func cancelOperation(_ sender: Any?) {
        close?()
    }
}

/// A row's Join, holding its child.
private final class SpaceRowButton: FormButton {
    /// The child it joins.
    var child: SpaceChild?
}

/// A group's header (3.16.3, [C33]): the chevron and the space's name, 28 pt; a click collapses or expands the group.
/// While the page's hover puts the pointer on it, it shows [C33]'s pill in the content's `rowHover`, radius 6, over its
/// whole width (the chevron sits 4 pt in, so the list pane's 8 pt inset would cut it); the pointing hand shows over it.
final class GroupHeaderView: NSView, RoomRowsHoverable {
    /// What a click does.
    var onClick: (() -> Void)?
    /// What the page's hover knows the header by: its space's name.
    let hoverElement: RoomRowsHover.Element
    /// The pointing hand over the header while a click collapses or expands it.
    let pointerHand = PointerHand()
    /// Whether the header shows its pill.
    private(set) var isHovered = false

    /// A header holding `row`, the header of the group titled `title`.
    init(row: NSView, title: String) {
        hoverElement = .group(title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        pointerHand.install(on: self) { [weak self] in self?.onClick != nil }
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The header's labels and chevron are the header's, so the header takes the click and the hover.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// Shows or drops the pill.
    func showHover(_ on: Bool) {
        guard on != isHovered else {
            return
        }
        isHovered = on
        HoverWork.lookChanges += 1
        applyPill()
    }

    /// Re-resolves the pill.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPill()
    }

    /// The pill's fill in the current appearance, or none.
    private func applyPill() {
        layer?.backgroundColor = isHovered ? FabricColor.resolved(.rowHover, in: DesignAppearance(effectiveAppearance)).color.cgColor : nil
    }

    /// A click collapses or expands the group.
    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    /// VoiceOver's press collapses or expands the group.
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }
}

/// The scroll view's flipped document.
private final class SpaceDocumentView: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}
