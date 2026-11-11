package import AppKit
internal import FabricCore
internal import FabricAccount
internal import FabricAPI
package import FabricPresentation
package import FabricProtocol
internal import FabricRichText

/// The glyph a join rule wears (DESIGN.md 2.8): `number` for a public room (and for a chunk without a rule, which the
/// spec reads as public), `lock` for every other rule.
nonisolated package enum JoinRuleGlyph {
    /// The glyph of `rule`.
    package static func of(_ rule: JoinRule?) -> SymbolName {
        switch rule {
        case nil, .public?: .number
        case .knock?, .invite?, .private?, .restricted?, .knockRestricted?, .unknown?: .lock
        }
    }
}

/// How the directory page sits (DESIGN.md 3.16.1): filling the conversation card as a page, or at a fixed size in a
/// sheet on the window while the window shows the directory that way.
nonisolated package enum DirectoryPlacement: Sendable, Equatable {
    /// Fills its container.
    case page
    /// A fixed size in a sheet of its own.
    case window(CGSize)
}

/// Browse Public Rooms (DESIGN.md 3.16.1, Slack's channel browser `channel-management/040`, `042`): a page with the
/// 78 pt header (the title, the server chip and the close button in the title row, the search field in the second),
/// the rooms in one bordered container in a centred column of at most 760 pt, Load More under it, and the address band
/// along the bottom. A guest has no search field and a 44 pt header.
///
/// ```swift
/// let page = DirectoryPageController(model: model, server: "example.org")
/// ```
package final class DirectoryPageController: NSViewController {
    /// The model whose state is shown.
    package let model: DirectoryModel
    /// The account's server, which the chip and the search field name.
    package let server: String
    /// How the page sits.
    package let placement: DirectoryPlacement
    /// Shows a world-readable room's preview (View); nil while the window has no preview to show, and View is absent.
    package var openPreview: ((PublicRoomSummary) -> Void)?
    /// Opens the room the address band names: its preview, or the conversation once the account is in it (3.16.1).
    package var openRoom: ((RoomLink) -> Void)?
    /// Opens a guest's Create an Account sheet (the guest captions' Create Account…); nil while nothing can open it,
    /// and the button is absent.
    package var createAccount: (() -> Void)?
    /// Shows Ask to Join's popover under a row's button, through the window's presentation (`showPopover`): a popover on
    /// screen, recorded off screen for a composition's test to answer.
    package var showAsk: (AskToJoinPopoverController, NSView) -> Void
    /// Closes the page.
    package var close: (() -> Void)?
    /// The search field.
    package private(set) var searchBox: FormTextBox?
    /// The rows' column.
    private let column = FormKit.column([], spacing: 12)
    /// The hovered row's room.
    private var hovered: RoomId?
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: DirectoryState?
    /// The band's row, which keeps to the content column.
    private var bandRow: NSView?
    /// The address field of the band.
    package let addressBox = FormTextBox(placeholder: FormsCopy.addressPlaceholder, height: 28)
    /// The band's Open, enabled once the field names a room.
    package let openButton = FormKit.button(FormsCopy.open, style: .outlined)

    /// A page over `model` for an account of `server`, placed as `placement` says, its popovers shown through
    /// `presentation`.
    package init(model: DirectoryModel, server: String, placement: DirectoryPlacement = .page, presentation: SurfacePresentation = .onScreen) {
        self.model = model
        self.server = server
        self.placement = placement
        showAsk = { content, anchor in presentation.showPopover(content, from: anchor) }
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header, the scrolling column and the band.
    override package func loadView() {
        let root = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
        /* As a page the card places the view by frame; in a sheet of its own its constraints size the sheet. */
        root.translatesAutoresizingMaskIntoConstraints = placement == .page
        let header = makeHeader()
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = FlippedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(column)
        let band = makeBand()
        for view in [header, scroll, band] as [NSView] {
            root.addSubview(view)
        }
        let clip = scroll.contentView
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
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
            column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 20),
        ])
        if let bandRow {
            bandRow.leadingAnchor.constraint(equalTo: column.leadingAnchor).isActive = true
        }
        let wide = column.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -40)
        wide.priority = .defaultHigh
        wide.isActive = true
        if case .window(let size) = placement {
            root.widthAnchor.constraint(equalToConstant: size.width).isActive = true
            root.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        }
        view = root
    }

    /// Follows the model and, unless the model already holds a list, lists the account's server's rooms, as a page and
    /// in a sheet of its own alike (3.16.1: the page opens on the server's rooms, a guest's included).
    override package func viewDidLoad() {
        super.viewDidLoad()
        follower = FormFollower(host: view) { [weak self] in
            guard let self else {
                return
            }
            self.draw(self.model.state)
        }
        if model.state.query == nil {
            listRooms()
        }
        follower?.update()
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// The header: the title row and, for a full account, the search row, over a hairline.
    private func makeHeader() -> NSView {
        let header = FormSurfaceView(fill: nil, edge: nil, radius: 0)
        let title = FormKit.label(FormsCopy.browseTitle, font: FabricFont.font(.headerTitle), ink: .nameText)
        let chip = FilterChip(title: FormsCopy.onServer(server))
        chip.menu = serverMenu()
        chip.isHidden = server.isEmpty
        let closeButton = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        let rule = HairlineView()
        for view in [title, chip, closeButton, rule] as [NSView] {
            header.addSubview(view)
        }
        let offersSearch = model.offersSearch
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: offersSearch ? 78 : 44),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            title.centerYAnchor.constraint(equalTo: header.topAnchor, constant: 22),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
            closeButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            chip.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            chip.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: chip.leadingAnchor, constant: -12),
            rule.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ])
        if offersSearch {
            let search = FormTextBox(placeholder: FormsCopy.searchRooms(on: server), glyph: .magnifyingglass, height: 28)
            search.onReturn = { [weak self] in self?.searchPressed() }
            header.addSubview(search)
            searchBox = search
            let wide = search.widthAnchor.constraint(equalToConstant: 560)
            wide.priority = .defaultHigh
            NSLayoutConstraint.activate([
                search.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
                search.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -20),
                search.topAnchor.constraint(equalTo: header.topAnchor, constant: 44),
                wide,
            ])
        }
        return header
    }

    /// The address band along the bottom: "Have an address?", the field and Open.
    private func makeBand() -> NSView {
        let band = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
        let rule = HairlineView()
        let label = FormKit.label(FormsCopy.haveAnAddress, font: FabricFont.font(size: 14, weight: .semibold, design: .standard), ink: .bodyText)
        let open = openButton
        open.target = self
        open.action = #selector(openPressed)
        open.isEnabled = false
        addressBox.onReturn = { [weak self] in self?.openPressed() }
        addressBox.onChange = { [weak self] text in self?.openButton.isEnabled = DirectoryAddress.link(text) != nil }
        let row = FormKit.row([label, addressBox, open], spacing: 12)
        bandRow = row
        row.setCustomSpacing(8, after: addressBox)
        for view in [rule, row] as [NSView] {
            band.addSubview(view)
        }
        let wide = addressBox.widthAnchor.constraint(equalToConstant: 360)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            band.heightAnchor.constraint(equalToConstant: 56),
            rule.topAnchor.constraint(equalTo: band.topAnchor),
            rule.leadingAnchor.constraint(equalTo: band.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: band.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: band.trailingAnchor, constant: -20),
            wide,
        ])
        return band
    }

    /// The server chip's menu: the account's server first.
    private func serverMenu() -> NSMenu {
        let menu = NSMenu()
        let own = NSMenuItem(title: server, action: #selector(ownServerChosen), keyEquivalent: "")
        own.target = self
        own.state = .on
        menu.addItem(own)
        return menu
    }

    /// Draws `state`: rows, skeletons, an empty state or a notice.
    private func draw(_ state: DirectoryState) {
        guard state != drawn else {
            return
        }
        drawn = state
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []
        if state.activity == .searching && state.rooms.isEmpty {
            views.append(Self.container(rows: (0..<6).map { _ in SkeletonRowView() }))
        } else if !state.rooms.isEmpty {
            var rows: [NSView] = state.rooms.map { room in
                DirectoryRows.row(room: room, offer: model.offer(for: room), joining: state.activity == .joining(room.id), page: self)
            }
            if state.activity == .loadingMore {
                rows += (0..<3).map { _ in SkeletonRowView() }
            }
            let list = Self.container(rows: rows)
            list.setAccessibilityLabel(FormsCopy.publicRoomsOn(server))
            views.append(list)
            if state.hasMore && state.activity != .loadingMore {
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
                views.append(holder)
            }
        } else if let query = state.query, state.activity == .idle, state.notice == nil {
            views.append(emptyState(searched: !query.text.isEmpty, server: query.server?.rawValue ?? server))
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
    }

    /// One bordered container of `rows`, hairlines between them ([C67] radius 10, `hairline` edge).
    package static func container(rows: [NSView]) -> NSView {
        let box = FormSurfaceView(fill: .cardBackground, edge: .hairline, radius: 10)
        box.setAccessibilityElement(true)
        box.setAccessibilityRole(.list)
        let stack = FormKit.column([], spacing: 0)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                stack.addArrangedSubview(HairlineView())
            }
            stack.addArrangedSubview(row)
        }
        FormKit.fillWidth(stack)
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    /// The text-only empty state: "No Public Rooms on example.org", or "No Results" with its line after a search.
    private func emptyState(searched: Bool, server: String) -> NSView {
        let title = FormKit.label(searched ? FormsCopy.noResults : FormsCopy.noPublicRooms(on: server), font: FabricFont.font(.emptyTitle), ink: .bodyText)
        var views: [NSView] = [title]
        if searched {
            views.append(FormKit.label(FormsCopy.noResultsBody, font: FabricFont.font(.emptyBody), ink: .metaText))
        }
        let stack = FormKit.column(views, spacing: 4)
        stack.alignment = .centerX
        stack.edgeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0)
        return stack
    }

    /// Searches for the field's text on the account's server.
    @objc private func searchPressed() {
        model.search(text: searchBox?.text ?? "", server: nil)
    }

    /// The account's server was chosen in the chip's menu.
    @objc private func ownServerChosen() {
        model.search(text: searchBox?.text ?? "", server: nil)
    }

    /// Load More was pressed.
    @objc private func loadMorePressed() {
        model.loadMore()
    }

    /// The close button was pressed.
    @objc private func closePressed() {
        close?()
    }

    /// Escape clears the search field, then closes the page.
    override package func cancelOperation(_ sender: Any?) {
        if let searchBox, !searchBox.text.isEmpty {
            searchBox.text = ""
            return
        }
        close?()
    }

    /// Open was pressed, or Return typed, in the address band: the room the field names opens, its preview or the
    /// conversation, a guest's included; text that names no room does nothing.
    @objc private func openPressed() {
        guard let link = DirectoryAddress.link(addressBox.text) else {
            return
        }
        openRoom?(link)
    }

    /// A row's outcome button was pressed: Join joins, Ask to Join and Ask Again open the popover, which sends the request
    /// with the message typed there, and View shows the preview.
    @objc fileprivate func outcomePressed(_ sender: DirectoryRowButton) {
        guard let room = sender.room else {
            return
        }
        switch sender.kind {
        case .join: model.join(room)
        case .askToJoin: showAsk(AskToJoinPopoverController { [weak self] message in self?.model.knock(room, message: message) }, sender)
        case .view: openPreview?(room)
        case .cancelRequest: model.cancelRequest(room)
        case .createAccount: createAccount?()
        }
    }

    /// Lists the rooms of the account's server, as the page does when it opens.
    package func listRooms() {
        model.search(text: "", server: nil)
    }
}

/// What the address band's field names (3.16.1): a room alias, a room ID, or a matrix.to or `matrix:` link to a room or
/// one of its events, parsed by FabricRichText's one parser of those forms (ES 1.7.4); nil for anything else (a user, a
/// web link, a name).
nonisolated package enum DirectoryAddress {
    /// The room `text` names, with the link's servers and intent.
    package static func link(_ text: String) -> RoomLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let alias = try? RoomAlias(trimmed) {
            return RoomLink(room: .alias(alias), event: nil, via: [], intent: .open)
        }
        if let room = try? RoomId(trimmed) {
            return RoomLink(room: .room(room), event: nil, via: [], intent: .open)
        }
        guard let link = MatrixLink.parse(trimmed) else {
            return nil
        }
        switch link.target {
        case .room(let room, let via):
            return RoomLink(room: Self.room(room), event: nil, via: via, intent: link.action == .join ? .join : .open)
        case .event(let room, let event, let via):
            return RoomLink(room: Self.room(room), event: event, via: via, intent: .open)
        case .user, .roomNotification:
            return nil
        }
    }

    /// FabricRichText's room reference as FabricAPI's.
    private static func room(_ room: FabricRichText.RoomOrAlias) -> FabricAPI.RoomOrAlias {
        switch room {
        case .id(let id): .room(id)
        case .alias(let alias): .alias(alias)
        }
    }
}

/// A row's button and what it does.
fileprivate final class DirectoryRowButton: FormButton {
    /// What the button does.
    enum Kind {
        /// Join.
        case join
        /// Ask to Join.
        case askToJoin
        /// View.
        case view
        /// Cancel Request.
        case cancelRequest
        /// Create Account….
        case createAccount
    }

    /// What it does.
    var kind = Kind.view
    /// The row's room.
    var room: PublicRoomSummary?
}

/// What one room row of the directory or the space browser shows (3.16.1).
@MainActor
package struct RoomRowContent {
    /// The room's ID, which colours its monogram.
    package let id: String
    /// The name.
    package let name: String
    /// The join-rule glyph.
    package let glyph: SymbolName
    /// The joined member count.
    package let memberCount: Int
    /// The topic, when it has one.
    package let topic: String?
    /// Whether the account has joined it.
    package let joined: Bool
    /// The caption of line 3, when the outcome has one.
    package let caption: String?
    /// The trailing buttons and indicators, leading to trailing.
    package let trailing: [NSView]

    /// Content of its parts.
    package init(id: String, name: String, glyph: SymbolName, memberCount: Int, topic: String?, joined: Bool, caption: String?, trailing: [NSView]) {
        self.id = id
        self.name = name
        self.glyph = glyph
        self.memberCount = memberCount
        self.topic = topic
        self.joined = joined
        self.caption = caption
        self.trailing = trailing
    }
}

/// One room row (3.16.1): a 36 pt rounded-square avatar, the join-rule glyph and the name in 14 pt Bold, a 13 pt
/// `metaText` line with Joined, the member count and the topic, a 12.5 pt caption line when the outcome has one, and
/// the buttons at the trailing end; `rowHover` while hovered. 64 pt, 82 pt with a caption.
package final class RoomRowView: FormSurfaceView {
    /// The titles of the row's trailing buttons, leading first (tests and diagnostics).
    package let trailingTitles: [String]

    /// A row showing `content`.
    package init(_ content: RoomRowContent) {
        trailingTitles = content.trailing.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }
        super.init(fill: nil, edge: nil, radius: 0)
        let glyph = FormKit.symbol(content.glyph, size: 12.5, weight: .semibold, ink: .metaText)
        glyph.hideFromVoiceOver()
        let title = FormKit.label(content.name, font: FabricFont.font(size: 14, weight: .bold, design: .standard), ink: .bodyText)
        let line1 = FormKit.row([glyph, title], spacing: 4)
        var parts: [(String, NSFont, ColourRole)] = []
        let meta = FormKit.metaFont
        if content.joined {
            parts.append(("\u{2713} ", meta, .primaryGreen))
            parts.append(("\(FormsCopy.joined) \u{00B7} ", meta, .metaText))
        }
        parts.append((FormsCopy.members(content.memberCount), meta, .metaText))
        if let topic = content.topic, !topic.isEmpty {
            parts.append((" \u{00B7} \(topic)", meta, .metaText))
        }
        let line2 = FormKit.label(parts: parts)
        var lines: [NSView] = [line1, line2]
        if let caption = content.caption {
            lines.append(FormKit.label(caption, font: FormKit.helpFont, ink: .metaText))
        }
        let text = FormKit.column(lines, spacing: 3)
        let avatar = AvatarView(side: 36, surface: .card)
        avatar.show(.roomMonogram(roomID: content.id, name: content.name))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        let end = FormKit.row(content.trailing, spacing: 8)
        for view in [avatar, text, end] as [NSView] {
            addSubview(view)
        }
        end.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: lines.count > 2 ? 82 : 64),
            avatar.widthAnchor.constraint(equalToConstant: 36),
            avatar.heightAnchor.constraint(equalToConstant: 36),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: end.leadingAnchor, constant: -12),
            end.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            end.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        let kind = content.glyph == .number ? "public room" : "private room"
        setAccessibilityLabel(([content.name, kind, FormsCopy.members(content.memberCount)] + [content.topic, content.caption].compactMap { $0 }).joined(separator: ", "))
    }

    /// Rows are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Hover fills the row.
    override package func mouseEntered(with event: NSEvent) {
        fill = .rowHover
    }

    /// Hover ends.
    override package func mouseExited(with event: NSEvent) {
        fill = nil
    }

    /// An outlined row button, 28 pt.
    package static func button(_ title: String, style: ContentButtonStyle = .outlined) -> FormButton {
        FormKit.button(title, style: style)
    }
}

/// What a directory row says and offers, as words (tests and diagnostics): its line 3 and its buttons' titles.
@MainActor
package enum DirectoryRowsText {
    /// The caption of line 3 for `offer`, nil where it has none.
    package static func caption(_ offer: DirectoryOffer) -> String? {
        DirectoryRows.caption(offer)
    }

    /// The titles of the buttons `room`'s row shows for `offer` on `page`, leading first.
    package static func buttons(of room: PublicRoomSummary, offer: DirectoryOffer, page: DirectoryPageController) -> [String] {
        DirectoryRows.row(room: room, offer: offer, joining: false, page: page).trailingTitles
    }
}

/// Builds the directory's rows.
@MainActor
private enum DirectoryRows {
    /// The row of `room` offering `offer`, its buttons reporting to `page`.
    static func row(room: PublicRoomSummary, offer: DirectoryOffer, joining: Bool, page: DirectoryPageController) -> RoomRowView {
        let name = room.name?.revealForDisplay() ?? room.alias?.rawValue ?? room.id.rawValue
        var trailing: [NSView] = []
        if room.worldReadable, page.openPreview != nil {
            trailing.append(button(FormsCopy.view, kind: .view, room: room, page: page))
        }
        if joining {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.translatesAutoresizingMaskIntoConstraints = false
            trailing.append(spinner)
        } else {
            switch offer {
            case .join: trailing.append(button(FormsCopy.join, kind: .join, room: room, page: page))
            case .askToJoin: trailing.append(button(FormsCopy.askToJoin, kind: .askToJoin, room: room, page: page))
            case .requestSent: trailing.append(button(FormsCopy.cancelRequest, kind: .cancelRequest, room: room, page: page))
            case .requestNotAccepted: trailing.append(button(FormsCopy.askAgain, kind: .askToJoin, room: room, page: page))
            case .needsFullAccount(.knock), .guestsNotAllowed:
                if page.createAccount != nil {
                    trailing.append(button(FormsCopy.createAccount, kind: .createAccount, room: room, page: page))
                }
            case .joined, .needsInvitation, .needsFullAccount, .banned: break
            }
        }
        return RoomRowView(
            RoomRowContent(
                id: room.id.rawValue, name: name, glyph: JoinRuleGlyph.of(room.joinRule), memberCount: room.memberCount,
                topic: room.topic?.revealForDisplay(), joined: offer == .joined, caption: caption(offer), trailing: trailing))
    }

    /// The caption of line 3, nil where the outcome has none.
    static func caption(_ offer: DirectoryOffer) -> String? {
        switch offer {
        case .requestSent: FormsCopy.requestSent
        case .requestNotAccepted: FormsCopy.requestNotAccepted
        case .needsInvitation: FormsCopy.needsInvitation
        case .needsFullAccount(.knock): FormsCopy.guestsCantAsk
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        case .guestsNotAllowed: FormsCopy.guestsNotAllowed
        case .banned: FormsCopy.banned
        case .join, .askToJoin, .joined: nil
        }
    }

    /// An outlined button of `kind` for `room`.
    static func button(_ title: String, kind: DirectoryRowButton.Kind, room: PublicRoomSummary, page: DirectoryPageController) -> DirectoryRowButton {
        let button = DirectoryRowButton(title: title, style: .outlined)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 28),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: button.intrinsicContentSize.width),
        ])
        button.kind = kind
        button.room = room
        button.target = page
        button.action = #selector(DirectoryPageController.outcomePressed(_:))
        return button
    }
}

/// A skeleton row of the loading state ([C38]): a 36 pt rounded block and two 8 pt bars at 40 and 70 percent of the
/// text column, in `skeleton`, never shimmering.
package final class SkeletonRowView: NSView {
    /// A 64 pt skeleton row.
    package init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let block = FormSurfaceView(fill: .skeleton, edge: nil, radius: 8)
        let first = FormSurfaceView(fill: .skeleton, edge: nil, radius: 4)
        let second = FormSurfaceView(fill: .skeleton, edge: nil, radius: 4)
        let guide = NSLayoutGuide()
        addLayoutGuide(guide)
        for view in [block, first, second] {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 64),
            block.widthAnchor.constraint(equalToConstant: 36),
            block.heightAnchor.constraint(equalToConstant: 36),
            block.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            block.centerYAnchor.constraint(equalTo: centerYAnchor),
            guide.leadingAnchor.constraint(equalTo: block.trailingAnchor, constant: 12),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            first.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            first.widthAnchor.constraint(equalTo: guide.widthAnchor, multiplier: 0.4),
            first.heightAnchor.constraint(equalToConstant: 8),
            first.bottomAnchor.constraint(equalTo: centerYAnchor, constant: -4),
            second.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            second.widthAnchor.constraint(equalTo: guide.widthAnchor, multiplier: 0.7),
            second.heightAnchor.constraint(equalToConstant: 8),
            second.topAnchor.constraint(equalTo: centerYAnchor, constant: 4),
        ])
        setAccessibilityElement(false)
    }

    /// Rows are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// A full-width 1 pt `hairline`.
package final class HairlineView: FormSurfaceView {
    /// A hairline.
    package init() {
        super.init(fill: .hairline, edge: nil, radius: 0)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    /// Hairlines are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Slack's outlined filter chip (`channel-management/040`): 28 pt, radius 6, a 1 pt `controlEdge`, 10 pt side
/// padding, the label in 13 pt Semibold `bodyText` and a 9 pt `chevron.down` 6 pt after it; hover fills it with
/// `rowHover` and a click opens its menu under it. Slack's chip has no system control, so it is Fabric's own view; its
/// menu is a system `NSMenu`.
package final class FilterChip: FormSurfaceView {
    /// The label.
    package let label: NSTextField

    /// A chip reading `title`.
    package init(title: String) {
        label = FormKit.label(title, font: FabricFont.font(size: 13, weight: .semibold, design: .standard), ink: .bodyText)
        super.init(fill: .cardBackground, edge: .controlEdge, radius: 6)
        let chevron = FormKit.symbol(.chevronDown, size: 9, weight: .semibold, ink: .bodyText)
        chevron.hideFromVoiceOver()
        let row = FormKit.row([label, chevron], spacing: 6)
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(title)
    }

    /// Chips are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Hover fills the chip.
    override package func mouseEntered(with event: NSEvent) {
        fill = .rowHover
    }

    /// Hover ends.
    override package func mouseExited(with event: NSEvent) {
        fill = .cardBackground
    }

    /// A click opens the menu under the chip.
    override package func mouseDown(with event: NSEvent) {
        menu?.popUp(positioning: nil, at: CGPoint(x: 0, y: bounds.height + 4), in: self)
    }
}

/// A flipped, clear document view, so a scroll view's content starts at its top.
private final class FlippedDocumentView: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}
