package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricAccount
internal import FabricAPI
package import FabricPresentation
package import FabricProtocol
internal import FabricRichText
internal import FabricRuntime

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
    /// Opens a result’s preview when a preview is available.
    package var openPreview: ((PublicRoomSummary) -> Void)?
    /// The main-pane directory sends people to the preview to choose an action.
    package var previewsUnjoinedRows = false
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
    /// The server chip, a keyboard stop whose menu Space, Return and ↓ open (3.16.6).
    package private(set) var serverChip: FilterChip?
    /// The rows drawn, top to bottom: ↑ and ↓ move keyboard focus between them (3.16.6).
    package private(set) var roomRows: [RoomRowView] = []
    /// The stops the page linked last, in a window of its own.
    private var linkedStops: [NSView] = []
    /// The scrolling documents watched so the key-view loop follows their rows (`PageKeyViews.watchDocuments`).
    private var documentWatches: [NotificationObservation] = []
    /// Extra layout passes asked for because the loop was linked over a stop not laid out yet (at most two in a row).
    private var unsizedRelinks = 0
    /// The rows' column.
    private let column = FormKit.column([], spacing: 12)
    /// The rows' one hover (3.16.1: `rowHover` on the row under the pointer, and its Join or Ask to Join green).
    package let hover = RoomRowsHover(container: .directory)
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
    /// Closes the directory.
    private let closeButton = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)

    /// The search control, or Close for guests.
    package var keyboardTarget: NSView { (searchBox?.field as NSView?) ?? closeButton }

    /// Puts the keyboard in the directory.
    package func focus() {
        _ = view
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
    }

    /// Commits field-editor contents locally before the page leaves its window.
    package func keepFieldEdits() {
        for box in [searchBox, addressBox].compactMap(\.self) {
            guard let editor = box.field.currentEditor() else { continue }
            let text = editor.string
            FormKit.window(of: view)?.endEditing(for: box.field)
            box.text = text
        }
    }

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
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(FormsCopy.browseTitle)
        /* As a page the card places the view by frame; in a sheet of its own its constraints size the sheet. */
        root.translatesAutoresizingMaskIntoConstraints = placement == .page
        let band = makeBand()
        let scroll = SpaceBrowserLayout.install(in: root, header: makeHeader(), column: column, band: band)
        hover.follow(scroll)
        if let bandRow {
            bandRow.leadingAnchor.constraint(equalTo: column.leadingAnchor).isActive = true
        }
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

    /// Decides the rows' hover again for the laid-out rows and, in a window of its own, links the key-view loop over
    /// the views the page now draws.
    override package func viewDidLayout() {
        super.viewDidLayout()
        hover.laidOut()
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

    /// Puts keyboard focus on the row at `index`, scrolled into view; false where there is none.
    @discardableResult
    package func focusRow(at index: Int) -> Bool {
        guard roomRows.indices.contains(index), let window = FormKit.window(of: view) else {
            return false
        }
        let row = roomRows[index]
        row.scrollToVisible(row.bounds)
        return window.makeFirstResponder(row)
    }

    /// ↑ or ↓ from `row`: the row above or below it; ↑ from the first row returns to the search field.
    private func step(_ step: RowStep, from row: RoomRowView) -> Bool {
        guard let index = roomRows.firstIndex(where: { $0 === row }) else {
            return false
        }
        switch step {
        case .down:
            return focusRow(at: index + 1)
        case .up:
            if index == 0, let field = searchBox?.field, let window = FormKit.window(of: view) {
                return window.makeFirstResponder(field)
            }
            return focusRow(at: index - 1)
        }
    }

    /// The header: the title row and, for a full account, the search row, over a hairline.
    private func makeHeader() -> NSView {
        let header = FormSurfaceView(fill: nil, edge: nil, radius: 0)
        let title = FormKit.label(FormsCopy.browseTitle, font: FabricFont.font(.headerTitle), ink: .nameText)
        let chip = FilterChip(title: FormsCopy.onServer(server))
        chip.menu = serverMenu()
        serverChip = chip
        chip.isHidden = server.isEmpty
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
            search.onChange = { [weak self] text in self?.model.typed(text) }
            search.onEscape = { [weak self] in self?.escapeFromField() ?? false }
            search.onDown = { [weak self] in self?.focusRow(at: 0) ?? false }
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
        addressBox.onEscape = { [weak self] in self?.escapeFromField() ?? false }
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
        // Taken before the old rows leave the window, which hands their focus to the window.
        let keyFocus = RoomRowsKeyFocus(holder: roomRows, in: view)
        defer { keyFocus.restore(on: roomRows) }
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []
        var hoverable: [any RoomRowsHoverable] = []
        defer { hover.show(hoverable) }
        roomRows = []
        let guestDenial: String? = if case .hiddenFromGuests(let server)? = state.notice {
            GuestCopy.directoryHidden(server)
        } else {
            nil
        }
        if let guestDenial {
            let text = FormKit.label(guestDenial, font: FormKit.metaFont, ink: .metaText, lines: 2)
            text.alignment = .center
            views.append(Self.centered([text]))
        } else if state.activity == .searching && state.rooms.isEmpty {
            views.append(Self.container(rows: (0..<6).map { _ in makeDirectoryLoadingRow() }))
        } else if !state.rooms.isEmpty {
            let roomRows = state.rooms.map { room in
                let refusal = state.noticeRoom == room.id ? state.notice.map(RoomCopy.notice) : nil
                return DirectoryRows.row(
                    room: room, offer: model.offer(for: room), joining: state.activity == .joining(room.id), refusal: refusal, page: self
                )
            }
            hoverable = roomRows
            self.roomRows = roomRows
            for row in roomRows {
                row.onStep = { [weak self, weak row] step in
                    guard let self, let row else {
                        return false
                    }
                    return self.step(step, from: row)
                }
            }
            var rows: [NSView] = roomRows
            if state.activity == .loadingMore {
                rows += (0..<3).map { _ in makeDirectoryLoadingRow() }
            }
            let list = Self.container(rows: rows)
            list.setAccessibilityLabel(FormsCopy.publicRoomsOn(server))
            views.append(list)
            if state.hasMore && state.activity != .loadingMore && state.listingRetry == nil {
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
        if let notice = state.notice, guestDenial == nil, !state.rooms.contains(where: { $0.id == state.noticeRoom }) {
            if state.listingRetry?.notice != notice {
                views.append(FormWeatherLine(RoomCopy.notice(notice)))
            }
        }
        if let retry = state.listingRetry {
            let line = FormWeatherLine(
                RoomCopy.notice(retry.notice), buttonTitle: FormsCopy.tryAgain, target: self, action: #selector(retryListingPressed)
            )
            line.button?.isEnabled = state.activity == .idle
            views.append(line)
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
        return Self.centered(views)
    }

    /// Centres a status or empty result in the directory's content column.
    private static func centered(_ views: [NSView]) -> NSStackView {
        let stack = FormKit.column(views, spacing: 4)
        stack.alignment = .centerX
        stack.edgeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0)
        for view in views {
            view.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        }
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

    /// Repeats the failed request without resubmitting uncommitted text in the search field.
    @objc private func retryListingPressed() {
        model.retryListing()
    }

    /// Load More was pressed.
    @objc private func loadMorePressed() {
        model.loadMore()
    }

    /// The close button was pressed.
    @objc private func closePressed() {
        close?()
    }

    /// Escape closes the pane and retains the search. Standalone render fixtures clear the field first.
    override package func cancelOperation(_ sender: Any?) {
        if placement != .page, let searchBox, !searchBox.text.isEmpty {
            searchBox.text = ""
            return
        }
        close?()
    }

    /// Handles a field editor’s Escape while the directory is mounted in the conversation card.
    private func escapeFromField() -> Bool {
        guard placement == .page else { return false }
        close?()
        return true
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

    /// Return and Enter on the focused button press it, as Space does: the person moved keyboard focus to this button,
    /// so it is their choice (3.16.6); the page has no default button, so Return never joins on its own.
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, [.carriageReturn, .enter].contains(event.specialKey) {
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }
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
    /// Whether the caption describes a room action's refusal.
    package let showsRefusal: Bool
    /// The trailing buttons and indicators, leading to trailing.
    package let trailing: [NSView]
    /// The trailing buttons that turn green while the row is hovered: the outcome's Join, Ask to Join or Ask Again.
    package let litWithRow: [FormButton]
    /// The picture, as the sidebar draws the conversation (a direct conversation its person); the room's monogram when nil.
    package let picture: AvatarContent?
    /// The photo the picture shows once it arrives.
    package let photo: MxcUri?
    /// Where the photo comes from.
    package let avatars: (any RoomAvatarImages)?

    /// Content of its parts.
    package init(
        id: String, name: String, glyph: SymbolName, memberCount: Int, topic: String?, joined: Bool, caption: String?, trailing: [NSView],
        litWithRow: [FormButton] = [], showsRefusal: Bool = false, picture: AvatarContent? = nil, photo: MxcUri? = nil,
        avatars: (any RoomAvatarImages)? = nil
    ) {
        self.picture = picture
        self.photo = photo
        self.avatars = avatars
        self.id = id
        self.name = name
        self.glyph = glyph
        self.memberCount = memberCount
        self.topic = topic
        self.joined = joined
        self.caption = caption
        self.showsRefusal = showsRefusal
        self.trailing = trailing
        self.litWithRow = litWithRow
    }
}

/// One room row (3.16.1): a 36 pt rounded-square avatar, the join-rule glyph and the name in 14 pt Bold, a 13 pt
/// `metaText` line with Joined, the member count and the topic, a 12.5 pt caption line when the outcome has one, and
/// the buttons at the trailing end. While its page's hover (`RoomRowsHover`) puts the pointer on it, it fills
/// `rowHover` and its outcome button (Join, Ask to Join, Ask Again) turns green. 64 pt, 82 pt with a caption. A click
/// on the row itself does what Return does (3.16.1: an unjoined row's click is View, a joined row's opens it) and shows
/// the hand where it does something; a row whose click only takes focus keeps the arrow.
package final class RoomRowView: FormSurfaceView, RoomRowsHoverable {
    /// The titles of the row's trailing buttons, leading first (tests and diagnostics).
    package let trailingTitles: [String]
    /// The trailing buttons VoiceOver offers as the row's actions.
    private let actionButtons: [NSButton]
    /// The trailing controls, which take their own clicks.
    private let controls: [NSView]
    /// What the page's hover knows the row by: its room.
    package let hoverElement: RoomRowsHover.Element
    /// The buttons that turn green while the row is hovered or holds keyboard focus.
    package let litWithRow: [FormButton]
    /// Whether the row shows its hover.
    package private(set) var isHovered = false
    /// What Return and VoiceOver's press on the row do: what a click on the row itself does in 3.16.1, opening a joined
    /// room or showing a world-readable room's preview; nil where the row only takes focus. Never Join or Ask to Join:
    /// those are the row's buttons', which the person reaches with Tab and presses, so nothing another person sees
    /// starts from Return on a row.
    package var onActivate: (() -> Void)? {
        didSet { FormKit.window(of: self)?.invalidateCursorRects(for: self) }
    }
    /// ↑ and ↓ on the row: the page moves keyboard focus and answers whether it did.
    package var onStep: ((RowStep) -> Bool)?
    /// The 2 pt `focusRing` ring, inset 2 pt with a 6 pt radius, shown while the row holds keyboard focus (3.16.6).
    package let focusRing = KeyFocusRingView(radius: 6)
    /// Whether the row holds keyboard focus.
    package private(set) var hasKeyFocus = false
    /// The conversation's name as the row shows it.
    package private(set) var title = ""
    /// The row's room ID.
    package private(set) var room = ""
    /// The name's label.
    private var titleLabel = NSTextField()
    /// The line under the name: Joined, the member count and the description.
    private var metaLabel = NSTextField()
    /// The picture the row shows.
    package private(set) var picture = AvatarContent.personNotKnown

    /// The words of the line under the name, as drawn ("✓ Joined · 45 members · …").
    package var metaText: String {
        metaLabel.stringValue
    }

    /// How the line under the name ends where it does not fit, as it is drawn: by the paragraph style of its text.
    package var metaLineEnding: NSLineBreakMode? {
        let text = try? AttributedString(metaLabel.attributedStringValue, including: \.appKit)
        return text?.runs.last?.appKit.paragraphStyle?.lineBreakMode
    }

    /// Whether the row draws its join-rule glyph; a direct conversation's row does not.
    package private(set) var showsGlyph = true

    /// Whether `picture` shows a person, as a direct conversation's does.
    static func isDirect(_ picture: AvatarContent?) -> Bool {
        switch picture {
        case .defaultAvatar, .personNotKnown: true
        case .photo, .roomMonogram, nil: false
        }
    }

    /// `text` cut at the end with an ellipsis where it does not fit: an attributed string's own paragraph style decides
    /// how its line ends, so the field's line-break mode alone leaves it clipped mid-letter.
    static func cutAtTheEnd(_ text: NSAttributedString) -> NSAttributedString {
        let cut = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        cut.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cut.length))
        return cut
    }

    /// `text` on one line: its line breaks and runs of white space each one space.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// How far below the row's top its name's label begins, laid out.
    package var titleInset: CGFloat {
        titleLabel.convert(titleLabel.bounds, to: self).minY.rounded()
    }

    /// How many lines the line under the name takes, laid out.
    package var metaLineCount: Int {
        let line = NSLayoutManager().defaultLineHeight(for: metaLabel.font ?? FormKit.metaFont)
        return max(1, Int((metaLabel.frame.height / line).rounded()))
    }

    /// A row showing `content`.
    package init(_ content: RoomRowContent) {
        trailingTitles = content.trailing.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }
        actionButtons = content.trailing.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty }
        controls = content.trailing.filter { $0 is NSControl }
        hoverElement = .room(content.id)
        litWithRow = content.litWithRow
        super.init(fill: nil, edge: nil, radius: 0)
        let glyph = FormKit.symbol(content.glyph, size: DirectoryRoomRowLayout.joinGlyphSize, weight: .semibold, ink: .metaText)
        glyph.hideFromVoiceOver()
        // A conversation pictured by a person is a direct one: the sidebar draws it with no join-rule glyph, and so does
        // this row (the owner's report of 2026-11-24).
        let direct = Self.isDirect(content.picture)
        glyph.isHidden = direct
        showsGlyph = !direct
        let title = FormKit.label(content.name, font: FabricFont.font(size: DirectoryRoomRowLayout.titleSize, weight: .bold, design: .standard), ink: .bodyText)
        self.title = content.name
        room = content.id
        titleLabel = title
        let line1 = FormKit.row([glyph, title], spacing: DirectoryRoomRowLayout.titleGap)
        var parts: [(String, NSFont, ColourRole)] = []
        let meta = FormKit.metaFont
        if content.joined {
            parts.append(("\u{2713} ", meta, .primaryGreen))
            parts.append(("\(FormsCopy.joined) \u{00B7} ", meta, .metaText))
        }
        parts.append((FormsCopy.members(content.memberCount), meta, .metaText))
        // The description is plain words on this one line, its line breaks spaces, cut at the row's end: a link in it is
        // not laid out as a link and never wraps; the whole description is the row's help tag and VoiceOver text (the
        // owner's report of 2026-11-24).
        let topic = content.topic.map(Self.oneLine)
        if let topic, !topic.isEmpty {
            parts.append((" \u{00B7} \(topic)", meta, .metaText))
        }
        let line2 = FormKit.label(parts: parts)
        line2.usesSingleLineMode = true
        line2.cell?.wraps = false
        line2.lineBreakMode = .byTruncatingTail
        line2.maximumNumberOfLines = 1
        line2.attributedStringValue = Self.cutAtTheEnd(line2.attributedStringValue)
        line2.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel = line2
        toolTip = content.topic.flatMap { $0.isEmpty ? nil : $0 }
        var lines: [NSView] = [line1, line2]
        if let caption = content.caption {
            let font = FabricFont.font(size: DirectoryRoomRowLayout.captionSize, weight: .regular, design: .standard)
            let label = FormKit.label(caption, font: font, ink: .metaText)
            if content.showsRefusal {
                let notice = NSStackView()
                let mark = FormKit.symbol(.exclamationmarkTriangle, size: FormFeedbackStyle.refusalMarkSide, ink: .metaText)
                FormFeedbackStyle.refusal.install(in: notice, mark: mark, words: label, action: nil)
                lines.append(notice)
            } else {
                lines.append(label)
            }
        }
        let text = FormKit.column(lines, spacing: DirectoryRoomRowLayout.lineGap)
        let avatar = AvatarView(side: DirectoryRoomRowLayout.portraitSide, surface: .card)
        let shown = content.picture ?? .roomMonogram(roomID: content.id, name: content.name)
        picture = shown
        avatar.show(shown, photo: content.photo, from: content.avatars)
        let end = FormKit.row(content.trailing, spacing: DirectoryRoomRowLayout.actionGap)
        DirectoryRoomRowLayout.install(in: self, portrait: avatar, text: text, actions: end, hasCaption: content.caption != nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        let kind = direct ? nil : content.glyph == .number ? "public room" : "private room"
        setAccessibilityLabel(([content.name, kind, FormsCopy.members(content.memberCount)].compactMap { $0 } + [content.topic, content.caption].compactMap { $0 }).joined(separator: ", "))
        addSubview(focusRing)
    }

    /// The row's buttons as its actions (3.16.6), each as its press does, only while enabled. Answered through the
    /// getter, which is what an outside client (VoiceOver) asks: a list set on the row never reached one (lint L44).
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        actionButtons.map { button in
            NSAccessibilityCustomAction(name: button.title) { [weak button] in
                guard let button, button.isEnabled else {
                    return false
                }
                button.performClick(nil)
                return true
            }
        }
    }

    /// Places the ring 2 pt inside the row.
    override package func layout() {
        super.layout()
        focusRing.frame = bounds.insetBy(dx: 2, dy: 2)
    }

    /// The row is a keyboard stop (3.16.6): Tab and ↑ ↓ reach it, and a click on it moves keyboard focus to it.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// A point on the row's avatar, name or lines is the row's own; its buttons keep their clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return controls.contains { hit === $0 || hit.isDescendant(of: $0) } ? hit : self
    }

    /// A click on the row's body, away from its buttons (which take their own clicks), moves keyboard focus to it.
    override package func mouseDown(with event: NSEvent) {
        FormKit.window(of: self)?.makeFirstResponder(self)
    }

    /// The click ends inside the row: it does what Return does (3.16.1); a release outside the row does nothing.
    override package func mouseUp(with event: NSEvent) {
        guard let onActivate, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        onActivate()
    }

    /// The hand over a row whose click opens something.
    override package func resetCursorRects() {
        if onActivate != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    /// Keyboard focus arrived: the ring shows and the outcome button turns green, as under the pointer.
    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showKeyFocus(true)
        }
        return accepted
    }

    /// Keyboard focus left: the ring goes, and the button is green only while the pointer is on the row.
    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            showKeyFocus(false)
        }
        return accepted
    }

    /// ↑ and ↓ move between rows; Return and Enter do what a click on the row does, and nothing on a row whose click
    /// only takes focus (they never reach a button of the row or the window).
    override package func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            switch event.specialKey {
            case .upArrow?:
                if onStep?(.up) == true {
                    return
                }
            case .downArrow?:
                if onStep?(.down) == true {
                    return
                }
            case .carriageReturn?, .enter?:
                // Only the row's own Return: one a focused button of the row passed up does not open or View.
                if FormKit.window(of: self)?.firstResponder === self {
                    onActivate?()
                }
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    /// VoiceOver's press does what Return does.
    override package func accessibilityPerformPress() -> Bool {
        guard let onActivate else {
            return false
        }
        onActivate()
        return true
    }

    /// Shows or drops the keyboard focus look.
    private func showKeyFocus(_ on: Bool) {
        hasKeyFocus = on
        focusRing.isHidden = !on
        litWithRow.forEach { $0.litByRow = on || isHovered }
    }

    /// Rows are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Fills the row `rowHover` and turns its outcome button green, or drops both.
    package func showHover(_ on: Bool) {
        guard on != isHovered else {
            return
        }
        isHovered = on
        HoverWork.lookChanges += 1
        fill = on ? .rowHover : nil
        litWithRow.forEach { $0.litByRow = on || hasKeyFocus }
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
    static func row(room: PublicRoomSummary, offer: DirectoryOffer, joining: Bool, refusal: String? = nil, page: DirectoryPageController) -> RoomRowView {
        let name = room.name?.revealForDisplay() ?? room.alias?.rawValue ?? room.id.rawValue
        var trailing: [NSView] = []
        var lit: [FormButton] = []
        if (page.previewsUnjoinedRows ? offer != .joined : room.worldReadable), page.openPreview != nil {
            trailing.append(button(FormsCopy.view, kind: .view, room: room, page: page))
        }
        if joining {
            let spinner = SlackSpinnerView()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            trailing.append(spinner)
        } else {
            switch offer {
            case .join where !page.previewsUnjoinedRows: lit.append(button(FormsCopy.join, kind: .join, room: room, page: page))
            case .askToJoin where !page.previewsUnjoinedRows: lit.append(button(FormsCopy.askToJoin, kind: .askToJoin, room: room, page: page))
            case .requestSent where !page.previewsUnjoinedRows: trailing.append(button(FormsCopy.cancelRequest, kind: .cancelRequest, room: room, page: page))
            case .requestNotAccepted where !page.previewsUnjoinedRows: lit.append(button(FormsCopy.askAgain, kind: .askToJoin, room: room, page: page))
            case .needsFullAccount(.knock), .guestsNotAllowed:
                if page.createAccount != nil {
                    trailing.append(button(FormsCopy.createAccount, kind: .createAccount, room: room, page: page))
                }
            default: break
            }
        }
        let row = RoomRowView(
            RoomRowContent(
                id: room.id.rawValue, name: name, glyph: JoinRuleGlyph.of(room.joinRule), memberCount: room.memberCount,
                topic: room.topic?.revealForDisplay(), joined: offer == .joined, caption: refusal ?? caption(offer),
                trailing: trailing + lit, litWithRow: lit, showsRefusal: refusal != nil))
        // Return on a row is a click on the row (3.16.6): a joined room opens, a world-readable one shows its preview.
        if offer == .joined, let open = page.openRoom {
            let id = room.id
            row.onActivate = { open(RoomLink(room: .room(id), event: nil, via: [], intent: .open)) }
        } else if room.worldReadable || page.previewsUnjoinedRows, let preview = page.openPreview {
            row.onActivate = { preview(room) }
        }
        return row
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

/// Supplies the directory's appearance to the static loading row used by public rooms and spaces.
@MainActor func makeDirectoryLoadingRow() -> SkeletonPlaceholderRow {
    SkeletonPlaceholderRow(.directoryRoom) { appearance in
        FabricColor.resolved(.skeleton, in: DesignAppearance(appearance)).color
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
/// `rowHover` where a click would reach it (`PointerHover`) and the pointing hand shows there, and a click opens its menu
/// under it. Slack's chip has no system control, so it is Fabric's own view; its menu is a system `NSMenu`.
package final class FilterChip: FormSurfaceView, PointerHoverable {
    /// The label.
    package let label: NSTextField
    /// The hover: only where the pointer is over the chip and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand over the chip while it has a menu to open.
    package let pointerHand = PointerHand()
    /// Whether the chip shows its hover.
    package private(set) var isHovered = false
    /// Opens the chip's menu under it; a test replaces it to record the menu, never popping one up.
    package var presentMenu: (NSMenu, NSView) -> Void = { menu, chip in
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: chip.bounds.height + 4), in: chip)
    }
    /// The 2 pt `focusRing` ring along the chip's shape, shown while it holds keyboard focus (3.16.6).
    package let focusRing = KeyFocusRingView(radius: 6)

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
        pointerHover.install(on: self)
        pointerHand.install(on: self) { [weak self] in self?.menu != nil }
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(title)
        addSubview(focusRing)
    }

    /// The ring along the chip's edge.
    override package func layout() {
        super.layout()
        focusRing.frame = bounds
    }

    /// The chip is a keyboard stop (3.16.6: the chips' menus are keyboard menus).
    override package var acceptsFirstResponder: Bool {
        menu != nil
    }

    /// Keyboard focus arrived: the ring shows.
    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            focusRing.isHidden = false
        }
        return accepted
    }

    /// Keyboard focus left: the ring goes.
    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            focusRing.isHidden = true
        }
        return accepted
    }

    /// Space, Return, Enter and ↓ open the menu, as on a pop-up button.
    override package func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        let opens = event.charactersIgnoringModifiers == " " || [.carriageReturn, .enter, .downArrow].contains(event.specialKey)
        if plain, opens, openMenu() {
            return
        }
        super.keyDown(with: event)
    }

    /// VoiceOver's press opens the menu.
    override package func accessibilityPerformPress() -> Bool {
        openMenu()
    }

    /// VoiceOver's Show Menu opens the menu.
    override package func accessibilityPerformShowMenu() -> Bool {
        openMenu()
    }

    /// Opens the menu under the chip; false without one.
    @discardableResult
    private func openMenu() -> Bool {
        guard let menu else {
            return false
        }
        presentMenu(menu, self)
        return true
    }

    /// Chips are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Hover fills the chip; it ends with the pointer leaving or something lying over the chip.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
        fill = hovered ? .rowHover : .cardBackground
    }

    /// A click opens the menu under the chip.
    override package func mouseDown(with event: NSEvent) {
        openMenu()
    }
}

/// The shared row focus outline in Fabric's appearance role.
package final class KeyFocusRingView: FormFocusOutlineView {
    /// A hidden ring whose palette follows the directory's current appearance.
    package init(radius: CGFloat) {
        super.init(radius: radius) { native in
            FabricColor.resolved(.focusRing, in: DesignAppearance(native)).color
        }
    }

    /// Focus outlines are built in code.
    package required init?(coder: NSCoder) { nil }
}

/// Keeps keyboard focus on a room's row across a redraw: a page draws its rows anew when its model's state changes (a
/// join under way, a page of results, the account's standing read), so the row, or the row's button, that held focus
/// before hands it to the same room's new row after (3.16.6: the keyboard user keeps their place).
@MainActor
package struct RoomRowsKeyFocus {
    /// The room whose row (or one of whose buttons) held focus; nil when none did.
    private let room: RoomRowsHover.Element?
    /// The page's window.
    private let window: NSWindow?

    /// What holds focus among `rows` of the page `view`, before the redraw.
    package init(holder rows: [RoomRowView], in view: NSView) {
        let window = FormKit.window(of: view)
        self.window = window
        let responder = window?.firstResponder as? NSView
        room = rows.first { row in responder.map { $0 === row || $0.isDescendant(of: row) } ?? false }?.hoverElement
    }

    /// Puts focus on the new row of the same room, when one held it before and the room is still listed.
    package func restore(on rows: [RoomRowView]) {
        guard let room, let row = rows.first(where: { $0.hoverElement == room }) else {
            return
        }
        window?.makeFirstResponder(row)
    }
}

/// The key-view loop of a page shown in a window of its own (the directory and the space browser as sheets): one chain
/// in reading order over the stops the page draws now (`KeyViewLoop`, DESIGN.md 3.32.5), relinked as rows come and go.
/// A page in the shell's card is linked by the shell's window instead.
@MainActor
package enum PageKeyViews {
    /// Links the stops under `root`, replacing `previous`; the stops linked.
    package static func link(_ root: NSView, replacing previous: [NSView]) -> [NSView] {
        // The rows in the scrolling document are laid out after the page's own pass: reading order needs their frames.
        root.layoutSubtreeIfNeeded()
        let chain = KeyViewLoop.chain(toolbar: [], regions: [], rest: root)
        KeyViewLoop.link(chain, replacing: previous)
        return chain.stops
    }

    /// Calls `relink` whenever a scrolling document under `root` changes size or scrolls: those documents lay their rows
    /// out after the page's own pass, so the loop the page linked would otherwise keep the rows' earlier places.
    package static func watchDocuments(in root: NSView, relink: @escaping @MainActor () -> Void) -> [NotificationObservation] {
        scrollViews(in: root).flatMap { scroll -> [NotificationObservation] in
            scroll.contentView.postsBoundsChangedNotifications = true
            var watches = [NotificationObservation(
                center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost, handler: relink)]
            if let document = scroll.documentView {
                document.postsFrameChangedNotifications = true
                watches.append(NotificationObservation(
                    center: .default, names: [NSView.frameDidChangeNotification], object: document, delivery: .duringPost, handler: relink))
            }
            return watches
        }
    }

    /// The scroll views under `view`, outermost first.
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
    }
}

/// A view of a page of room rows that its page's hover lights: a room row or a space browser's group header.
@MainActor
package protocol RoomRowsHoverable: HoverLook {
    /// What the page's hover knows the view by.
    var hoverElement: RoomRowsHover.Element { get }
}

/// The hover of a page of room rows (Browse Public Rooms 3.16.1, the space browser 3.16.3): one `HoverTracker` over the
/// page's scroll view, never a tracking area per row. On every move, exit, scroll and relayout it decides which one row
/// or group header is under the pointer where a click there would reach the page (none under a card, a popover or the
/// band lying over it), and only that one shows its hover: a row its `rowHover` and its Join or Ask to Join green, a
/// group header its pill. A redraw of the rows forgets the hover, and the next layout lights the row then under the
/// pointer.
@MainActor
package final class RoomRowsHover {
    /// What a page's hover can be on.
    package enum Element: Hashable, Sendable {
        /// The row of the room of this ID.
        case room(String)
        /// The group header of the space of this name (the space browser's).
        case group(String)
    }

    /// The tracker.
    package let tracker: HoverTracker<Element>
    /// The page's scroll view, the container.
    private weak var scroll: NSScrollView?
    /// The views the rows' draw last made, by element.
    private var views: [Element: any RoomRowsHoverable] = [:]
    /// Follows the scroll view's clip view scrolling.
    private var scrollObservation: NotificationObservation?

    /// The hover of a page of `kind`; its trace counts lines on the system's clock, which only paces the log.
    package init(container kind: HoverContainerKind) {
        tracker = HoverTracker(container: kind, clock: TimeSourceInstantClock(.system))
        tracker.element = { [weak self] point in self?.element(at: point) }
        tracker.elementKind = { element in
            switch element {
            case .room: .row
            case .group: .header
            case nil: .none
            }
        }
        tracker.changed = { [weak self] old, new in
            guard let self else {
                return
            }
            if let old {
                self.views[old]?.showHover(false)
            }
            if let new {
                self.views[new]?.showHover(true)
            }
        }
    }

    /// The view the hover is on now, nil when none.
    package var hovered: (any RoomRowsHoverable)? {
        tracker.current.flatMap { views[$0] }
    }

    /// Follows `scroll`, the page's scroll view: its scrolling decides the hover again.
    func follow(_ scroll: NSScrollView) {
        self.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.tracker.recompute(.scroll)
        }
    }

    /// The rows were drawn again as `views`: the old ones' hover is forgotten (they left the page), and the layout that
    /// follows lights the one under the pointer.
    func show(_ views: [any RoomRowsHoverable]) {
        tracker.forget()
        self.views = Dictionary(views.map { ($0.hoverElement, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The page laid out: the tracking area follows the scroll view and the hover is decided again.
    func laidOut() {
        if let scroll {
            tracker.install(on: scroll)
        }
        tracker.recompute(.layout)
    }

    /// The row or group header under `point` (window coordinates): where the window's hit test lands inside the scroll
    /// view, the drawn view holding what it hits; nil where it lands on anything else.
    private func element(at point: CGPoint) -> Element? {
        guard let scroll else {
            return nil
        }
        switch scroll.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: scroll) else {
                return nil
            }
            return views.first { hit.isDescendant(of: $0.value) }?.key
        case .nothing:
            return nil
        case .outsideWindow:
            return views.first { $0.value.convert($0.value.bounds, to: nil).contains(point) }?.key
        }
    }
}
