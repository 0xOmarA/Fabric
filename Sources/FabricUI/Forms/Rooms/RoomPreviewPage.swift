package import AppKit
internal import FabricComponents
internal import FabricAPI
internal import FabricCore
internal import FabricJSON
package import FabricPresentation
internal import FabricStrings
internal import FabricWork
package import FabricSync

/// The room preview (DESIGN.md 3.15.3, 3.15.8) of a room the account has not joined, over `RoomPreviewModel`: the
/// space browser's 78 pt header (the room's name and the close button, its topic under them), the join sheet's room
/// card (picture, name, address and joined member count), then the recent messages of a world-readable room, dimmed
/// and read-only and followed while the preview is open, or the one line saying what joining shows; a footer band
/// carries Join, Ask to Join, or the caption that says why neither is offered. Closing stops the peek.
///
/// ```swift
/// let page = RoomPreviewPageController(model: preview, photos: session.avatars, offers: offers)
/// page.join = { preview in join(preview.summary.id) }
/// ```
package final class RoomPreviewPageController: NSViewController {
    /// The model whose state is shown.
    package let model: RoomPreviewModel
    /// Where the room's picture comes from; nil draws its monogram only.
    private weak var photos: (any RoomAvatarImages)?
    /// What the account may do, as the window's gates read it.
    package let offers: RoomPreviewOffers
    /// Joins the previewed room.
    package var join: ((UnjoinedRoomPreview) -> Void)?
    /// Asks to join the previewed room with the typed message.
    package var askToJoin: ((UnjoinedRoomPreview, String) -> Void)?
    /// Closes the page.
    package var close: (() -> Void)?
    /// Shows Ask to Join's popover under the footer's button; tests replace it to hold the popover instead.
    package var showAsk: (AskToJoinPopoverController, NSView) -> Void = { content, anchor in FormPopovers.show(content, from: anchor) }
    /// Whether an explicit membership action is awaiting its answer.
    package var actionInProgress = false {
        didSet { actionButton.isEnabled = !actionInProgress }
    }
    /// The action's answer, shown beneath the room without replacing it.
    package var actionNotice: String? {
        didSet { if isViewLoaded { draw(model.state) } }
    }
    /// A recorded knock takes the place of the action button.
    package var requestSent = false {
        didSet { if isViewLoaded { draw(model.state) } }
    }
    /// With the server and local membership facts, the page offers the available action.
    package var resolveOffer: ((UnjoinedRoomPreview) -> RoomPreviewOffer)? {
        didSet { if isViewLoaded { draw(model.state) } }
    }

    /// The entry action currently available to the account.
    package func offer(for preview: UnjoinedRoomPreview) -> RoomPreviewOffer {
        resolveOffer?(preview) ?? offers.offer(for: preview.action)
    }

    /// Keeps the preview’s keyboard usable while its entry action waits for an answer.
    package func beginMembershipAction() {
        if FormKit.window(of: view)?.firstResponder === actionButton { focus() }
        actionInProgress = true
        actionNotice = nil
    }

    /// The footer's button: Join or Ask to Join, hidden when neither is offered.
    package let actionButton = FormKit.dialogButton(FormsCopy.join, style: .green)
    /// The footer's caption, when the preview offers no button.
    package let caption = FormKit.label("", font: FormKit.metaFont, ink: .metaText, lines: 2)
    /// Closes the preview or returns to the directory.
    private let closeButton = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)

    /// The first keyboard stop in the preview.
    package var keyboardTarget: NSView { closeButton }

    /// Moves keyboard focus to the preview.
    package func focus() {
        _ = view
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
    }

    /// The header's title.
    private let titleLabel = FormKit.label("", font: FabricFont.font(.headerTitle), ink: .nameText)
    /// The header's second row: the topic.
    private let subtitle = FormKit.label("", font: FormKit.metaFont, ink: .metaText)
    /// The body's column.
    private let column = FormKit.column([], spacing: 12)
    /// The footer band.
    private let band = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
    /// The address the person asked for when the preview reads the room by the ID it resolved to (a link by alias), shown
    /// when the lookup fails (C-299).
    package var requestedAddress: String?
    /// The card's avatar.
    private let avatar = AvatarView(side: 48, surface: .card)
    /// The picture subscription, released when the page goes or the room changes.
    private var photo: (uri: MxcUri, token: MediaInterestToken)?
    /// Follows the model.
    private var follower: FormFollower?
    /// What the body shows, as words: the card's lines, then each message line or the one line (tests and VoiceOver).
    package private(set) var shownLines: [String] = []
    /// Where the account's Join from this preview stands, as the window reports it.
    package private(set) var attempt: RoomPreviewJoinAttempt = .none
    /// The footer's line for `attempt`: Joining… with its spinner, or the refusal; nil with no attempt.
    private var attemptLine: NSView?
    /// Opens a page in the default browser: an account limit's Learn More under a refused Join (tests read what it opens).
    package var openPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Shows where the Join from this preview stands (DESIGN.md 3.21.1–2): the preview stays while the join is
    /// unsettled and keeps a refusal under the attempted Join.
    package func show(_ attempt: RoomPreviewJoinAttempt) {
        self.attempt = attempt
        guard isViewLoaded else {
            return
        }
        draw(model.state)
    }

    /// A page over `model`, drawing the room's picture from `photos`, offering what `offers` allows.
    package init(model: RoomPreviewModel, photos: (any RoomAvatarImages)?, offers: RoomPreviewOffers) {
        self.model = model
        self.photos = photos
        self.offers = offers
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Releases the picture's subscription.
    isolated deinit {
        if let photo {
            photos?.release(photo.token)
        }
    }

    /// The header, the scrolling body and the footer band.
    override package func loadView() {
        let root = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.roomPreviewTitle())
        /* The conversation card places the page by frame. */
        root.translatesAutoresizingMaskIntoConstraints = true
        _ = SpaceBrowserLayout.install(in: root, header: makeHeader(), column: column, band: band)
        let rule = HairlineView()
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        actionButton.refusesFirstClick = true
        caption.translatesAutoresizingMaskIntoConstraints = false
        for view in [rule, actionButton, caption] as [NSView] {
            band.addSubview(view)
        }
        NSLayoutConstraint.activate([
            rule.topAnchor.constraint(equalTo: band.topAnchor),
            rule.leadingAnchor.constraint(equalTo: band.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: band.trailingAnchor),
            actionButton.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            caption.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            caption.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
        ])
        view = root
    }

    /// Follows the model.
    override package func viewDidLoad() {
        super.viewDidLoad()
        follower = FormFollower(host: view) { [weak self] in
            guard let self else {
                return
            }
            self.draw(self.model.state)
        }
        follower?.update()
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// The page leaves the screen however it was closed (the close button, Escape, a join, a newer form, the account
    /// leaving): the model stops following the room, so no peek request leaves after the close (3.15.8).
    override package func viewWillDisappear() {
        super.viewWillDisappear()
        model.close()
    }

    /// The 78 pt header: the room's name and the close button, then its topic.
    private func makeHeader() -> NSView {
        let header = FormSurfaceView(fill: nil, edge: nil, radius: 0)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        SpaceBrowserLayout.installHeader(in: header, title: titleLabel, subtitle: subtitle, close: closeButton, rule: HairlineView())
        return header
    }

    /// Draws `state`.
    private func draw(_ state: RoomPreviewState) {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []
        var lines: [String] = []
        switch state {
        case .idle, .loading:
            titleLabel.stringValue = L10n.roomPreviewTitle()
            subtitle.stringValue = ""
            views.append(Self.skeleton(rows: 1))
            showFooter(nil)
        case .failed(let target, let failure):
            // The lookup failed before any summary: the address the person used, else the ID it was for, stays under
            // the title, never an ID an address resolved to (C-299).
            let asked = requestedAddress ?? target.rawValue
            titleLabel.stringValue = L10n.roomPreviewTitle()
            subtitle.stringValue = asked
            lines.append(asked)
            let line = Self.words(failure)
            views.append(failureLine(failure))
            lines.append(line)
            showFooter(nil)
        case .showing(let preview):
            let summary = preview.summary
            let name = RoomPreviewText.name(of: summary)
            titleLabel.stringValue = name
            subtitle.stringValue = summary.topic?.revealForDisplay() ?? ""
            let detail = RoomPreviewText.detail(of: summary)
            views.append(card(summary, name: name, detail: detail))
            lines.append(name)
            if let topic = summary.topic?.revealForDisplay(), !topic.isEmpty {
                lines.append(topic)
            }
            if let detail {
                lines.append(detail)
            }
            let offer = offer(for: preview)
            let joinRefusal = offer == .join ? refusalLine() : nil
            if let joinRefusal {
                views.append(joinRefusal.view)
                lines.append(joinRefusal.text)
            }
            switch preview.content {
            case .peeking:
                views.append(Self.skeleton(rows: 3))
            case .peeked(let peek):
                let messages = RoomPreviewText.messages(of: peek)
                if messages.isEmpty {
                    // A read that found no messages says so, unlike a failed or gated one (C-101).
                    let line = L10n.roomPreviewNoMessages()
                    views.append(FormKit.label(line, font: FormKit.metaFont, ink: .metaText))
                    lines.append(line)
                } else {
                    views.append(messageList(messages, in: summary.id))
                    lines += messages.map(\.line)
                }
            case .notPeekable:
                if joinRefusal == nil, let line = RoomPreviewText.contentLine(for: offer) {
                    views.append(FormKit.label(line, font: FormKit.metaFont, ink: .metaText))
                    lines.append(line)
                }
            case .peekFailed:
                let line = L10n.roomPreviewMessagesUnavailable()
                if preview.summaryFailure == nil { views.append(retryLine(line)) }
                lines.append(line)
            }
            if let failure = preview.summaryFailure {
                let line = Self.words(failure)
                views.append(failureLine(failure))
                lines.append(line)
            } else if preview.followFailed {
                let line = L10n.roomPreviewMessagesUnavailable()
                views.append(retryLine(line))
                lines.append(line)
            }
            showPhoto(of: summary, name: name)
            showFooter(offer)
        }
        if let actionNotice { views.append(FormWeatherLine(actionNotice)) }
        for item in views {
            column.addArrangedSubview(item)
            if !(item is FormWeatherLine) && !(item is SlackSpinnerView) {
                item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
        shownLines = lines
    }

    /// The footer for `offer`: the button for Join and Ask to Join, the caption for the rest, nothing while the room is
    /// not known.
    private func showFooter(_ offer: RoomPreviewOffer?) {
        actionButton.isHidden = true
        actionButton.isEnabled = !actionInProgress
        caption.isHidden = true
        if requestSent {
            caption.stringValue = FormsCopy.requestSent
            caption.isHidden = false
            return
        }
        switch offer {
        case .join?:
            actionButton.title = FormsCopy.join
            actionButton.isHidden = join == nil
        case .askToJoin?:
            actionButton.title = FormsCopy.askToJoin
            actionButton.isHidden = askToJoin == nil
        case .caption(let text)?:
            caption.stringValue = text
            caption.isHidden = false
        case .nothing?, nil:
            break
        }
        showAttempt(joinable: offer == .join && join != nil)
    }

    /// The footer's account of the attempted Join: Joining… with a spinner beside the held button, or the refusal with
    /// Try Again in the button's place when the same request may succeed.
    private func showAttempt(joinable: Bool) {
        attemptLine?.removeFromSuperview()
        attemptLine = nil
        guard joinable else {
            return
        }
        let line: NSView
        switch attempt {
        case .none:
            return
        case .joining:
            let sentence = FormKit.label(L10n.timelineWaitingJoin(), font: FormKit.metaFont, ink: .metaText)
            line = AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(side: Self.joiningSpinnerSide), sentence: sentence)
            actionButton.isEnabled = false
        case .refused(_, let retry):
            actionButton.title = FormsCopy.tryAgain
            actionButton.isHidden = !retry
            return
        case .refusedForLimit:
            actionButton.isHidden = true
            return
        }
        line.translatesAutoresizingMaskIntoConstraints = false
        band.addSubview(line)
        NSLayoutConstraint.activate([
            line.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            line.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -12),
        ])
        attemptLine = line
    }

    /// Keeps the reason the room could not be joined beside its summary.
    private func refusalLine() -> (text: String, view: NSView)? {
        switch attempt {
        case .none, .joining:
            return nil
        case .refused(let text, _):
            return (text, FormWeatherLine(text))
        case .refusedForLimit(let text, _):
            return (text, FormWeatherLine(text, buttonTitle: FormsCopy.learnMore, target: self, action: #selector(learnMorePressed)))
        }
    }

    /// The side of the footer's Joining… spinner (DESIGN.md 3.21.1).
    private static let joiningSpinnerSide = RoomPreviewMetrics.joiningSpinnerSide

    /// The join sheet's room card at the preview's size: a 48 pt picture, the name in 15 pt Bold, then the address and
    /// member count.
    private func card(_ summary: RoomPreviewSummary, name: String, detail: String?) -> NSView {
        let card = FormSurfaceView(fill: .cardBackground, edge: .hairline, radius: 12)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.removeFromSuperview()
        let title = FormKit.label(name, font: FabricFont.font(size: 15, weight: .bold, design: .standard), ink: .bodyText)
        var rows: [NSView] = [title]
        if let detail {
            rows.append(FormKit.label(detail, font: FormKit.metaFont, ink: .metaText))
        }
        let text = FormKit.column(rows, spacing: 2)
        card.addSubview(avatar)
        card.addSubview(text)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 48),
            avatar.heightAnchor.constraint(equalToConstant: 48),
            avatar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            avatar.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            avatar.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -16),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -16),
            text.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
        ])
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel([name, detail].compactMap { $0 }.joined(separator: ", "))
        return card
    }

    /// The shared read-only message list with its foreground resolved against the conversation card.
    private func messageList(_ messages: [RoomPreviewMessage], in room: RoomId) -> NSView {
        RoomPreviewMessageList(
            messages.map { .init(sender: $0.sender, body: $0.body, spoken: $0.line, time: $0.time, portrait: portrait(of: $0, in: room)) },
            title: L10n.roomPreviewRecentMessages(),
            senderFont: FabricFont.font(size: RoomPreviewMessageList.senderSize, weight: .bold, design: .standard), bodyFont: FormKit.bodyFont,
            timeFont: FabricFont.font(size: RoomPreviewMessageList.timeSize, weight: .regular, design: .standard)
        ) { native in
            let appearance = DesignAppearance(native)
            let background = FabricColor.resolved(.cardBackground, in: appearance)
            let body = FabricColor.resolved(.bodyText, in: appearance)
            let name = FabricColor.resolved(.nameText, in: appearance)
            return (Self.previewInk(name, over: background, fallback: body), Self.previewInk(body, over: background, fallback: body))
        }
    }

    /// A peeked message's sender picture, as the transcript draws it: their photo from the room's member state through
    /// the window's pictures, their default picture until it arrives and when they have none; none for a sender whose
    /// ID does not read as one.
    private func portrait(of message: RoomPreviewMessage, in room: RoomId) -> NSView? {
        guard let user = try? UserId(message.senderID) else {
            return nil
        }
        let view = AvatarView(side: RoomPreviewMessageList.portraitSide, surface: .card)
        view.show(person: user, photo: message.photo.flatMap { try? MxcUri($0) }, in: room, from: photos)
        return view
    }

    /// Keeps the preview subdued while preserving the message-body contrast floor on its actual card.
    private static func previewInk(_ foreground: SRGBValue, over background: SRGBValue, fallback: SRGBValue) -> NSColor {
        let opacity = background.relativeLuminance < RoomPreviewMessageList.darkPlateMaximumLuminance ? RoomPreviewMessageList.darkOpacity : RoomPreviewMessageList.lightOpacity
        let subdued = foreground.withAlpha(opacity).over(background)
        let contrast = RoomPreviewMessageList.minimumContrast
        if subdued.contrast(with: background) >= contrast { return subdued.color }
        return foreground.contrast(with: background) >= contrast ? foreground.color : fallback.color
    }

    /// Shows the room's picture once it arrives, its monogram until then and when it has none.
    private func showPhoto(of summary: RoomPreviewSummary, name: String) {
        if let uri = summary.avatar, photo?.uri == uri { return }
        if let photo {
            photos?.release(photo.token)
            self.photo = nil
        }
        avatar.show(.roomMonogram(roomID: summary.id.rawValue, name: name))
        guard let uri = summary.avatar, let photos else {
            return
        }
        let token = photos.subscribe(uri, pixels: 96) { [weak self] image in
            self?.avatar.show(.photo(image))
        }
        photo = (uri, token)
    }

    /// The place of what is still read, drawn at once as the directory's loading rows are, never a lone spinner (C-18):
    /// the room's card while its summary is read (one row), its messages while they are (three); VoiceOver reads one
    /// line for it.
    static func skeleton(rows: Int) -> NSView {
        let column = FormKit.column((0..<rows).map { _ in makeDirectoryLoadingRow() }, spacing: 0)
        column.setAccessibilityElement(true)
        column.setAccessibilityRole(.group)
        column.setAccessibilityLabel(L10n.roomPreviewLoading())
        return column
    }

    /// The line of a summary that could not be had: the lookup's own failure, a server out of reach told apart from one
    /// that refused, never the line about the room's messages (C-299).
    static func words(_ failure: RoomPreviewFailure) -> String {
        switch failure {
        case .notFound: L10n.roomPreviewNotFound()
        case .notAllowed: L10n.roomPreviewNotAllowed()
        case .unavailable: L10n.roomPreviewLookupUnreachable()
        case .refused: L10n.roomPreviewLookupRefused()
        }
    }

    /// The line saying why the room's lookup failed: with Try Again when trying again may help (the server could not
    /// answer, or answered with another refusal), without it when the server said the room is not there or not for this
    /// account, which a retry could only hear again (C-299).
    private func failureLine(_ failure: RoomPreviewFailure) -> FormWeatherLine {
        switch failure {
        case .unavailable, .refused: retryLine(Self.words(failure))
        case .notFound, .notAllowed: FormWeatherLine(Self.words(failure))
        }
    }

    /// A retry for the failed read below content already available.
    private func retryLine(_ text: String) -> FormWeatherLine {
        FormWeatherLine(text, buttonTitle: FormsCopy.tryAgain, target: self, action: #selector(retryPressed))
    }

    /// Repeats the failed read.
    @objc private func retryPressed() {
        model.retry()
    }

    /// Join or Ask to Join was pressed.
    @objc private func actionPressed() {
        guard !actionInProgress, !requestSent, case .showing(let preview) = model.state else {
            return
        }
        switch offer(for: preview) {
        case .join: join?(preview)
        case .askToJoin:
            showAsk(AskToJoinPopoverController { [weak self] message in self?.askToJoin?(preview, message) }, actionButton)
        case .caption, .nothing: break
        }
    }

    /// Learn More under a Join refused for an account limit: its page.
    @objc private func learnMorePressed() {
        if case .refusedForLimit(_, let page) = attempt { openPage(page) }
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

/// What the account may do from a preview, read by the window from its account's capabilities.
nonisolated package struct RoomPreviewOffers: Sendable, Equatable {
    /// Whether the account may join rooms.
    package let mayJoin: Bool
    /// Whether the account may ask to join rooms.
    package let mayKnock: Bool

    /// Offers of their parts.
    package init(mayJoin: Bool, mayKnock: Bool) {
        self.mayJoin = mayJoin
        self.mayKnock = mayKnock
    }

    /// What the footer offers for the preview's `action`.
    package func offer(for action: RoomPreviewAction) -> RoomPreviewOffer {
        switch action {
        case .join, .joinRestricted, .acceptInvite: mayJoin ? .join : .nothing
        case .joinRestrictedOrKnock: mayJoin ? .join : mayKnock ? .askToJoin : .nothing
        case .knock: mayKnock ? .askToJoin : .caption(FormsCopy.guestsCantAsk)
        case .needsInvitation: .caption(FormsCopy.needsInvitation)
        case .banned: .caption(FormsCopy.banned)
        case .alreadyJoined: .nothing
        }
    }
}

/// What a preview's footer offers.
nonisolated package enum RoomPreviewOffer: Sendable, Equatable {
    /// Join.
    case join
    /// Ask to Join.
    case askToJoin
    /// A caption saying why neither is offered.
    case caption(String)
    /// Nothing.
    case nothing
}

/// One peeked message, as the preview shows it.
nonisolated package struct RoomPreviewMessage: Sendable, Equatable {
    /// The sender's display name in the room, else their user ID.
    package let sender: String
    /// The message's plain text.
    package let body: String
    /// The sender's user ID, whose picture the row draws.
    package var senderID: String = ""
    /// When it was sent, as the transcript writes a moment ("Oct 28, 2025 at 10:00 AM"); nil when the event has no
    /// timestamp.
    package var time: String? = nil
    /// The sender's photo in the room's member state (`avatar_url`), if they set one.
    package var photo: String? = nil

    /// The message as one line, "Bob: hello".
    package var line: String {
        "\(sender): \(body)"
    }
}

/// The words of a preview, read from its summary and peek.
nonisolated package enum RoomPreviewText {
    /// The room's name, else its address, else its ID.
    package static func name(of summary: RoomPreviewSummary) -> String {
        summary.name?.revealForDisplay() ?? summary.alias?.rawValue ?? summary.id.rawValue
    }

    /// "#room:example.org · 12 members", or the part that is known.
    package static func detail(of summary: RoomPreviewSummary) -> String? {
        let parts = [summary.alias?.rawValue, FormsCopy.members(Int(clamping: summary.joinedMembers))].compactMap { $0 }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The one line under the card of a room that cannot be peeked: what joining or asking shows (3.15.8); none where
    /// the footer's caption already says why.
    package static func contentLine(for offer: RoomPreviewOffer) -> String? {
        switch offer {
        case .join: L10n.roomPreviewJoinToSee()
        case .askToJoin: L10n.roomPreviewAskToSee()
        case .caption, .nothing: nil
        }
    }

    /// The text messages of `peek`, oldest first, each named by its sender's display name in the peeked state.
    package static func messages(of peek: RoomPeek) -> [RoomPreviewMessage] {
        var names: [String: String] = [:]
        var photos: [String: String] = [:]
        for received in peek.state + peek.events {
            guard case .object(let event) = received.jsonValue(), case .string("m.room.member")? = event["type"],
                case .string(let user)? = event["state_key"], case .object(let content)? = event["content"]
            else {
                continue
            }
            if case .string(let name)? = content["displayname"], !name.isEmpty {
                names[user] = name
            }
            if case .string(let photo)? = content["avatar_url"], !photo.isEmpty {
                photos[user] = photo
            }
        }
        return peek.events.compactMap { received in
            guard case .object(let event) = received.jsonValue(), case .string("m.room.message")? = event["type"],
                case .string(let sender)? = event["sender"], case .object(let content)? = event["content"],
                case .string(let body)? = content["body"]
            else {
                return nil
            }
            let sent: String? = if case .number(let stamp)? = event["origin_server_ts"], let milliseconds = try? stamp.int64() {
                TimeFormatter.current.moment(of: ServerInstant(milliseconds: milliseconds))
            } else {
                nil
            }
            return RoomPreviewMessage(sender: names[sender] ?? sender, body: body, senderID: sender, time: sent, photo: photos[sender])
        }
    }
}

/// Where a Join from the room preview stands, as the window reports it to the page.
package enum RoomPreviewJoinAttempt: Equatable {
    /// No Join was pressed, or its account is over.
    case none
    /// The join is sent and the account's membership is not settled.
    case joining
    /// The server refused it: the sentence, and whether the same request may succeed when tried again.
    case refused(String, retry: Bool)
    /// The server refused it for an account limit with a page about it: the sentence and the page Learn More opens; never
    /// a Try Again, since the same request would be refused again (DESIGN 3.21.3, C-303).
    case refusedForLimit(String, page: URL)

    /// The refusal of `refusal`: a room's access rule, a ban or a guest refusal offers no Try Again, since the same
    /// request would be refused again; a failure to reach the room does. An account limit says "your server".
    package static func refused(_ refusal: JoinRefusal) -> RoomPreviewJoinAttempt {
        refused(refusal, server: "")
    }

    /// `refused(_:)`, an account limit naming `server`, the account's, with its page when the server gave one.
    package static func refused(_ refusal: JoinRefusal, server: String) -> RoomPreviewJoinAttempt {
        let text = GuestCopy.joinRefusal(refusal, server: server)
        if case .notGuestSpecific = refusal.guest, let page = RoomAdminCopy.limitPage(RoomAdminFailure(refusal.reason, limit: refusal.limit)) {
            return .refusedForLimit(text, page: page)
        }
        return .refused(text, retry: offersRetry(refusal))
    }

    /// Whether the same join may succeed when tried again after `refusal`.
    private static func offersRetry(_ refusal: JoinRefusal) -> Bool {
        guard case .notGuestSpecific = refusal.guest else {
            return false
        }
        switch refusal.reason {
        // A refusal or an account limit (DESIGN 3.21.3, C-303) would be met again: no Try Again.
        case .rejected(let code): return code.rawValue != "M_FORBIDDEN" && code.rawValue != "M_USER_LIMIT_EXCEEDED"
        case .notPermittedByServer, .cancelled: return false
        case .gaveUp, .localFault, .concurrentEditing, .preconditionFailed, .notConfirmed: return true
        }
    }
}
