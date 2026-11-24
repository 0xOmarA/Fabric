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
    private let offers: RoomPreviewOffers
    /// How the page sits.
    package let placement: DirectoryPlacement
    /// Joins the previewed room.
    package var join: ((UnjoinedRoomPreview) -> Void)?
    /// Asks to join the previewed room with the typed message.
    package var askToJoin: ((UnjoinedRoomPreview, String) -> Void)?
    /// Closes the page.
    package var close: (() -> Void)?
    /// Shows Ask to Join's popover under the footer's button; tests replace it to hold the popover instead.
    package var showAsk: (AskToJoinPopoverController, NSView) -> Void = { content, anchor in FormPopovers.show(content, from: anchor) }
    /// The footer's button: Join or Ask to Join, hidden when neither is offered.
    package let actionButton = FormKit.dialogButton(FormsCopy.join, style: .green)
    /// The footer's caption, when the preview offers no button.
    package let caption = FormKit.label("", font: FormKit.metaFont, ink: .metaText, lines: 2)
    /// The header's title.
    private let titleLabel = FormKit.label("", font: FabricFont.font(.headerTitle), ink: .nameText)
    /// The header's second row: the topic.
    private let subtitle = FormKit.label("", font: FormKit.metaFont, ink: .metaText)
    /// The body's column.
    private let column = FormKit.column([], spacing: 12)
    /// The footer band.
    private let band = FormSurfaceView(fill: .cardBackground, edge: nil, radius: 0)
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

    /// Shows where the Join from this preview stands (DESIGN.md 3.21.1–2): the preview stays while the join is
    /// unsettled and keeps a refusal under the attempted Join.
    package func show(_ attempt: RoomPreviewJoinAttempt) {
        self.attempt = attempt
        guard isViewLoaded else {
            return
        }
        if case .showing(let preview) = model.state {
            showFooter(offers.offer(for: preview.action))
        } else {
            showFooter(nil)
        }
    }

    /// A page over `model`, drawing the room's picture from `photos`, offering what `offers` allows.
    package init(model: RoomPreviewModel, photos: (any RoomAvatarImages)?, offers: RoomPreviewOffers, placement: DirectoryPlacement = .page) {
        self.model = model
        self.photos = photos
        self.offers = offers
        self.placement = placement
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
        root.translatesAutoresizingMaskIntoConstraints = placement == .page
        let header = makeHeader()
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = FlippedFormDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(column)
        column.alignment = .leading
        let rule = HairlineView()
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        caption.translatesAutoresizingMaskIntoConstraints = false
        for view in [rule, actionButton, caption] as [NSView] {
            band.addSubview(view)
        }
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
            band.heightAnchor.constraint(equalToConstant: 56),
            rule.topAnchor.constraint(equalTo: band.topAnchor),
            rule.leadingAnchor.constraint(equalTo: band.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: band.trailingAnchor),
            actionButton.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            caption.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            caption.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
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
        let closeButton = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        let rule = HairlineView()
        for view in [titleLabel, closeButton, subtitle, rule] as [NSView] {
            header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 78),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            titleLabel.centerYAnchor.constraint(equalTo: header.topAnchor, constant: 22),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
            closeButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -20),
            subtitle.centerYAnchor.constraint(equalTo: header.topAnchor, constant: 61),
            rule.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ])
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
            views.append(Self.spinner())
            showFooter(nil)
        case .failed(_, let failure):
            titleLabel.stringValue = L10n.roomPreviewTitle()
            subtitle.stringValue = ""
            let line = Self.words(failure)
            views.append(FormWeatherLine(line))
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
            let offer = offers.offer(for: preview.action)
            switch preview.content {
            case .peeking:
                views.append(Self.spinner())
            case .peeked(let peek):
                let messages = RoomPreviewText.messages(of: peek)
                views.append(messageList(messages))
                lines += messages.map(\.line)
            case .notPeekable:
                if let line = RoomPreviewText.contentLine(for: offer) {
                    views.append(FormKit.label(line, font: FormKit.metaFont, ink: .metaText))
                    lines.append(line)
                }
            case .peekFailed:
                let line = L10n.roomPreviewMessagesUnavailable()
                views.append(FormWeatherLine(line))
                lines.append(line)
            }
            showPhoto(of: summary, name: name)
            showFooter(offer)
        }
        for item in views {
            column.addArrangedSubview(item)
            if !(item is FormWeatherLine) && !(item is NSProgressIndicator) {
                item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
        shownLines = lines
    }

    /// The footer for `offer`: the button for Join and Ask to Join, the caption for the rest, nothing while the room is
    /// not known.
    private func showFooter(_ offer: RoomPreviewOffer?) {
        actionButton.isHidden = true
        actionButton.isEnabled = true
        caption.isHidden = true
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
        case .refused(let text, let retry):
            line = FormWeatherLine(text)
            actionButton.title = FormsCopy.tryAgain
            actionButton.isHidden = !retry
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
    private func messageList(_ messages: [RoomPreviewMessage]) -> NSView {
        RoomPreviewMessageList(
            messages.map { .init(sender: $0.sender, body: $0.body, spoken: $0.line) }, title: L10n.roomPreviewRecentMessages(),
            senderFont: FabricFont.font(size: RoomPreviewMessageList.senderSize, weight: .bold, design: .standard), bodyFont: FormKit.bodyFont
        ) { native in
            let appearance = DesignAppearance(native)
            let background = FabricColor.resolved(.cardBackground, in: appearance)
            let body = FabricColor.resolved(.bodyText, in: appearance)
            let name = FabricColor.resolved(.nameText, in: appearance)
            return (Self.previewInk(name, over: background, fallback: body), Self.previewInk(body, over: background, fallback: body))
        }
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
        guard photo?.uri != summary.avatar else {
            return
        }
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

    /// The shared work indicator while the preview is read.
    private static func spinner() -> NSView {
        let spinner = SlackSpinnerView()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        return spinner
    }

    /// The line of a summary that could not be had.
    private static func words(_ failure: RoomPreviewFailure) -> String {
        switch failure {
        case .notFound: L10n.roomPreviewNotFound()
        case .notAllowed: L10n.roomPreviewNotAllowed()
        case .unavailable, .refused: L10n.roomPreviewMessagesUnavailable()
        }
    }

    /// Join or Ask to Join was pressed.
    @objc private func actionPressed() {
        guard case .showing(let preview) = model.state else {
            return
        }
        switch offers.offer(for: preview.action) {
        case .join: join?(preview)
        case .askToJoin:
            showAsk(AskToJoinPopoverController { [weak self] message in self?.askToJoin?(preview, message) }, actionButton)
        case .caption, .nothing: break
        }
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
        for received in peek.state + peek.events {
            guard case .object(let event) = received.jsonValue(), case .string("m.room.member")? = event["type"],
                case .string(let user)? = event["state_key"], case .object(let content)? = event["content"],
                case .string(let name)? = content["displayname"], !name.isEmpty
            else {
                continue
            }
            names[user] = name
        }
        return peek.events.compactMap { received in
            guard case .object(let event) = received.jsonValue(), case .string("m.room.message")? = event["type"],
                case .string(let sender)? = event["sender"], case .object(let content)? = event["content"],
                case .string(let body)? = content["body"]
            else {
                return nil
            }
            return RoomPreviewMessage(sender: names[sender] ?? sender, body: body)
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

    /// The refusal of `refusal`: a room's access rule, a ban or a guest refusal offers no Try Again, since the same
    /// request would be refused again; a failure to reach the room does.
    package static func refused(_ refusal: JoinRefusal) -> RoomPreviewJoinAttempt {
        .refused(GuestCopy.joinRefusal(refusal), retry: offersRetry(refusal))
    }

    /// Whether the same join may succeed when tried again after `refusal`.
    private static func offersRetry(_ refusal: JoinRefusal) -> Bool {
        guard case .notGuestSpecific = refusal.guest else {
            return false
        }
        switch refusal.reason {
        case .rejected(let code): return code.rawValue != "M_FORBIDDEN"
        case .notPermittedByServer, .cancelled: return false
        case .gaveUp, .localFault, .concurrentEditing, .preconditionFailed, .notConfirmed: return true
        }
    }
}
