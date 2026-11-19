package import AppKit
package import FabricPresentation
package import FabricSync
internal import FabricStrings
package import FabricUI
package import FabricCore

/// The bar that takes the composer's place when the account cannot send in the shown room ([C60], ES 1.4.7): an invite
/// with Decline, Block… (where it names its inviter and the account may ignore people) and Accept, an Accept the server
/// refused (its sentence, the invite kept with Decline), a request to join
/// someone refused ("Your request to join wasn't accepted", with Ask Again while the knock conditions hold), or the line
/// of a room the account left. From the press of Accept until its join ends, the bar says "Joining…" and Accept is
/// disabled, so the press shows at once and cannot be repeated; whatever the standing shows meanwhile keeps that state
/// while it still offers Accept. It sits in the composer's slot, container and glass: a 44 pt shape for a one-line caption and
/// 64 pt when the caption wraps; the caption is 14 pt in the label colour, 12 pt in from the leading edge, or centred
/// when the bar has no button; the buttons are 28 pt capsules on the trailing side, 8 pt apart, and the one action that
/// moves forward is the bar's only tinted control.
///
/// An invitation's bar names who sent it, their display name in Semibold and their user ID after it in the secondary
/// colour ("Sam Taylor (@sam:example.org) invited you"), since the name is theirs to choose; under that, in 13 pt, the
/// warning when they carry the name or picture of someone the account knows (`exclamationmark.triangle.fill` in
/// `warningGlyph`, "This is not the Alice Smith you know. Their ID is @mallory:evil.org.") and the line saying the
/// account shares no conversation with them (hostile-input A6). Such a bar is as tall as its lines plus 12 pt above and
/// below, 64 pt at least.
///
/// ```swift
/// let bar = RoomStandingBar(actions: RoomStandingActions(accept: { ended in ...; ended() }, decline: { ... }))
/// bar.show(RoomStandingBar.content(of: .invited(.open(party))))
/// ```
package final class RoomStandingBar: NSView, ComposerReplacementBar {
    /// The line.
    package let line = NSTextField(wrappingLabelWithString: "")
    /// Accept (join the room the invite names): the bar's forward action.
    package let acceptButton = ComposerBarButton(title: AppCopy.acceptInvite, forward: true)
    /// Decline (reject the invite, which also settles a refused Accept).
    package let declineButton = ComposerBarButton(title: AppCopy.declineInvite, forward: false)
    /// Block… (ignore whoever sent the invite, which hides every invitation they send, and decline it; hostile-input B17).
    package let blockButton = ComposerBarButton(title: L10n.invitationBlock(), forward: false)
    /// Ask Again (a refused request's new request, written in the popover it opens): the bar's forward action.
    package let askAgainButton = ComposerBarButton(title: FormsCopy.askAgain, forward: true)
    /// Go to New Room (a replaced room's successor the account is in): the bar's forward action, which sends nothing.
    package let goToNewRoomButton = ComposerBarButton(title: L10n.standingGoToNewRoom(), forward: true)
    /// Join New Room (a replaced room's successor the account may join and is not in): the bar's forward action, which
    /// joins it, so its tooltip and VoiceOver help say the people there will see the join.
    package let joinNewRoomButton = ComposerBarButton(title: L10n.standingJoinNewRoom(), forward: true)
    /// Keep Unencrypted (a failed change turning encryption on, DC 9.4): releases the hold for what is sent afterwards.
    package let keepUnencryptedButton = ComposerBarButton(title: L10n.encryptionChangeKeepUnencrypted(), forward: false)
    /// Try Again (a failed change turning encryption on): sends the change again; the bar's forward action.
    package let retryEncryptionButton = ComposerBarButton(title: L10n.encryptionChangeTryAgain(), forward: true)
    /// What the buttons do.
    private let actions: RoomStandingActions
    /// What the bar shows.
    package private(set) var shown = StandingBarContent(line: "", buttons: [])
    /// Whether an Accept pressed on this bar still runs: the bar says "Joining…" and Accept is disabled.
    package private(set) var isAccepting = false
    /// The caption's inset from the leading edge, and the last button's from the trailing edge.
    private static let inset: CGFloat = 12
    /// The caption's gap to the first button, and the gap between buttons.
    private static let gap: CGFloat = 8

    /// A bar whose buttons do `actions`.
    package init(actions: RoomStandingActions) {
        self.actions = actions
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: RoomPaneController.composerHeight))
        line.font = FabricFont.font(size: 14, weight: .regular, design: .standard)
        line.textColor = FabricColor.color(.glassLabel)
        line.maximumNumberOfLines = 2
        line.lineBreakMode = .byTruncatingTail
        line.setVoiceOverRole(.staticText)
        acceptButton.target = self
        acceptButton.action = #selector(accept(_:))
        declineButton.target = self
        declineButton.action = #selector(decline(_:))
        blockButton.target = self
        blockButton.action = #selector(block(_:))
        blockButton.hasDestructiveAction = true
        askAgainButton.target = self
        askAgainButton.action = #selector(askAgain(_:))
        goToNewRoomButton.target = self
        goToNewRoomButton.action = #selector(goToNewRoom(_:))
        joinNewRoomButton.target = self
        joinNewRoomButton.action = #selector(joinNewRoom(_:))
        joinNewRoomButton.toolTip = L10n.standingJoinNewRoomHelp()
        joinNewRoomButton.setVoiceOverHelp(L10n.standingJoinNewRoomHelp())
        keepUnencryptedButton.target = self
        keepUnencryptedButton.action = #selector(keepUnencrypted(_:))
        retryEncryptionButton.target = self
        retryEncryptionButton.action = #selector(retryEncryption(_:))
        addSubview(line)
        addSubview(declineButton)
        addSubview(blockButton)
        addSubview(acceptButton)
        addSubview(askAgainButton)
        addSubview(goToNewRoomButton)
        addSubview(joinNewRoomButton)
        addSubview(keepUnencryptedButton)
        addSubview(retryEncryptionButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as the composer's geometry is stated.
    override package var isFlipped: Bool {
        true
    }

    /// What the pane shows below the timeline for `standing`: the composer while joined, not read yet, or for a
    /// standing the bar has nothing to say about; the bar otherwise.
    package static func content(of standing: RoomStanding) -> PaneStanding {
        switch standing {
        case .notRead, .joined, .other:
            .composer
        case .invited(.open(let party?)):
            .bar(StandingBarContent(invitation: InvitationCaption(party), buttons: [.accept, .decline, .block]))
        case .invited(.open(nil)):
            .bar(StandingBarContent(line: AppCopy.invitedLine, buttons: [.accept, .decline]))
        case .invited(.acceptRefused(let refusal)):
            .bar(StandingBarContent(line: GuestCopy.joinRefusal(refusal), buttons: [.decline]))
        case .requestRefused(let request):
            .bar(StandingBarContent(line: FormsCopy.requestNotAccepted, buttons: request.askAgain ? [.askAgain] : []))
        case .left(let departure):
            .bar(StandingBarContent(line: GuestCopy.departureLine(departure), buttons: []))
        case .replaced:
            .bar(StandingBarContent(line: L10n.standingReplacedLine(), buttons: [.goToNewRoom]))
        case .readOnly:
            .bar(StandingBarContent(line: L10n.standingReadOnlyLine(), buttons: []))
        case .encryptionChangeFailed:
            // Nothing is sent until the person chooses (DC 9.4): the composer gives its place to the two choices.
            .bar(StandingBarContent(line: L10n.encryptionChangeFailed(), buttons: [.keepUnencrypted, .retryEncryption]))
        }
    }

    /// What a replaced room's bar shows for `offer` (nil while it is read): Go to New Room where the account is in the new
    /// room, Join New Room where it may join it (a join the people there see, so the button says so), the reason in the
    /// line where it may not, and no button while unknown.
    package static func replacedContent(offering offer: SuccessorOffer?) -> PaneStanding {
        switch offer {
        case .open?:
            .bar(StandingBarContent(line: L10n.standingReplacedLine(), buttons: [.goToNewRoom]))
        case .join?:
            .bar(StandingBarContent(line: L10n.standingReplacedLine(), buttons: [.joinNewRoom]))
        case .caption(.needsInvitation)?, .askToJoin?:
            .bar(StandingBarContent(line: L10n.standingReplacedInviteOnly(), buttons: []))
        case .caption(.restricted)?, .caption(.guestsNotAllowed)?, .caption(.versionUnsupported)?:
            .bar(StandingBarContent(line: L10n.standingReplacedClosed(), buttons: []))
        case .none?, nil:
            .bar(StandingBarContent(line: L10n.standingReplacedLine(), buttons: []))
        }
    }

    /// Shows `content`; while an Accept runs and `content` still offers Accept, the line says "Joining…" and Accept is
    /// disabled. Content that no longer offers Accept (the room joined, or the Accept refused) ends the waiting.
    package func show(_ content: StandingBarContent) {
        shown = content
        if !content.buttons.contains(.accept) {
            isAccepting = false
        }
        let text = isAccepting ? L10n.timelineWaitingJoin() : content.line
        if !isAccepting, let invitation = content.invitation {
            line.maximumNumberOfLines = 0
            line.lineBreakMode = .byWordWrapping
            line.attributedStringValue = invitation.attributed()
        } else {
            line.maximumNumberOfLines = 2
            line.lineBreakMode = .byTruncatingTail
            line.stringValue = text
        }
        line.setVoiceOverLabel(text)
        setAccessibilityLabel(text)
        acceptButton.isEnabled = !isAccepting
        acceptButton.isHidden = !content.buttons.contains(.accept)
        declineButton.isHidden = !content.buttons.contains(.decline)
        blockButton.isHidden = !content.buttons.contains(.block)
        askAgainButton.isHidden = !content.buttons.contains(.askAgain)
        goToNewRoomButton.isHidden = !content.buttons.contains(.goToNewRoom)
        joinNewRoomButton.isHidden = !content.buttons.contains(.joinNewRoom)
        keepUnencryptedButton.isHidden = !content.buttons.contains(.keepUnencrypted)
        retryEncryptionButton.isHidden = !content.buttons.contains(.retryEncryption)
        line.alignment = content.buttons.isEmpty ? .center : .natural
        needsLayout = true
    }

    /// The bar's height at `width`: 44 pt while the caption takes one line, 64 pt when it wraps to its second; an
    /// invitation's lines with 12 pt above and below, 64 pt at least, once it says more than who sent it.
    package func barHeight(forWidth width: CGFloat) -> CGFloat {
        let height = captionHeight(width: captionWidth(barWidth: width))
        if shown.invitation?.hasNotes == true, !isAccepting {
            return max(64, (height + 2 * Self.inset).rounded(.up))
        }
        return height > 20 ? 64 : 44
    }

    /// The buttons shown, in their order on the trailing side: Decline, Block…, then the forward action.
    private var shownButtons: [ComposerBarButton] {
        [declineButton, blockButton, acceptButton, askAgainButton, goToNewRoomButton, joinNewRoomButton, keepUnencryptedButton, retryEncryptionButton]
            .filter { !$0.isHidden }
    }

    /// The caption's width in a bar `barWidth` wide, beside the buttons.
    private func captionWidth(barWidth: CGFloat) -> CGFloat {
        let buttons = shownButtons
        let buttonsWidth = buttons.reduce(0) { $0 + $1.capsuleWidth } + CGFloat(max(buttons.count - 1, 0)) * Self.gap
        let trailing = buttons.isEmpty ? Self.inset : Self.inset + buttonsWidth + Self.gap
        return max(barWidth - Self.inset - trailing, 1)
    }

    /// The caption's height at `width`, wrapped at words: the field's own string carries its tail truncation, which
    /// would measure every caption as one line.
    private func captionHeight(width: CGFloat) -> CGFloat {
        let caption =
            shown.invitation.flatMap { isAccepting ? nil : $0.attributed() }
            ?? NSAttributedString(string: line.stringValue, attributes: [.font: line.font ?? FabricFont.font(size: 14, weight: .regular, design: .standard)])
        return caption.boundingRect(with: CGSize(width: width, height: 1_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
    }

    /// The caption 12 pt in, vertically centred; the buttons on the trailing side, 8 pt apart, 12 pt from the edge.
    package override func layout() {
        super.layout()
        let width = captionWidth(barWidth: bounds.width)
        let height = shown.invitation?.hasNotes == true && !isAccepting ? captionHeight(width: width) : min(captionHeight(width: width), 40)
        line.frame = NSRect(x: Self.inset, y: (bounds.height - height) / 2, width: width, height: height)
        var x = bounds.width - Self.inset
        for button in shownButtons.reversed() {
            let buttonWidth = button.capsuleWidth
            x -= buttonWidth
            button.frame = NSRect(x: x, y: (bounds.height - ComposerBarButton.height) / 2, width: buttonWidth, height: ComposerBarButton.height)
            x -= Self.gap
        }
    }

    /// Accept: the bar says "Joining…" at once and Accept is disabled until the join ends, however it ends.
    @objc package func accept(_ sender: Any?) {
        guard !isAccepting else {
            return
        }
        showAccepting()
        actions.accept { [weak self] in
            self?.endAccepting()
        }
    }

    /// An Accept runs for the room: the bar says "Joining…" and Accept is disabled, for a bar built while the room's
    /// join still runs (the conversation shown again before it ended) as for the one pressed.
    package func showAccepting() {
        isAccepting = true
        show(shown)
    }

    /// The room's Accept ended: the bar shows its standing again.
    package func endAccepting() {
        isAccepting = false
        show(shown)
    }

    /// Decline.
    @objc package func decline(_ sender: Any?) {
        actions.decline()
    }

    /// Block…: asks first, then ignores the inviter and declines.
    @objc package func block(_ sender: Any?) {
        actions.block()
    }

    /// Ask Again: the request popover under the button.
    @objc package func askAgain(_ sender: Any?) {
        actions.askAgain(askAgainButton)
    }

    /// Go to New Room.
    @objc package func goToNewRoom(_ sender: Any?) {
        actions.goToNewRoom()
    }

    /// Join New Room.
    @objc package func joinNewRoom(_ sender: Any?) {
        actions.joinNewRoom()
    }

    /// Try Again on a failed change turning encryption on.
    @objc package func retryEncryption(_ sender: Any?) {
        actions.retryEncryption()
    }

    /// Keep Unencrypted after a failed change turning encryption on.
    @objc package func keepUnencrypted(_ sender: Any?) {
        actions.keepUnencrypted()
    }
}

/// What the pane shows below the timeline.
package enum PaneStanding: Equatable {
    /// The composer.
    case composer
    /// The standing bar with this content.
    case bar(StandingBarContent)
}

/// What the standing bar shows.
package struct StandingBarContent: Equatable {
    /// The sentence, and for an invitation its lines one under another: what VoiceOver reads.
    package let line: String
    /// The buttons beside it.
    package let buttons: Set<StandingBarButton>
    /// An invitation's words about who sent it, which the bar draws in place of `line`; nil for any other bar.
    package let invitation: InvitationCaption?

    /// Content from its parts.
    package init(line: String, buttons: Set<StandingBarButton>) {
        self.line = line
        self.buttons = buttons
        invitation = nil
    }

    /// This content without `button`, its line and invitation kept.
    package func without(_ button: StandingBarButton) -> StandingBarContent {
        var buttons = self.buttons
        buttons.remove(button)
        guard let invitation else {
            return StandingBarContent(line: line, buttons: buttons)
        }
        return StandingBarContent(invitation: invitation, buttons: buttons)
    }

    /// An invitation's bar, saying who sent it.
    package init(invitation: InvitationCaption, buttons: Set<StandingBarButton>) {
        line = invitation.lines.joined(separator: "\n")
        self.buttons = buttons
        self.invitation = invitation
    }
}

/// What an invitation's bar says of its sender (hostile-input A6): who they are by name and user ID; a warning when
/// they carry the name or picture of someone the account knows under another ID; and a line when the account shares
/// no conversation with them.
package struct InvitationCaption: Equatable {
    /// The inviter.
    package let inviter: InviterName
    /// The name (else the ID) of the person the account knows whose name or picture the inviter carries; nil when none.
    package let resembles: UserText?
    /// Whether the account shares no conversation with the inviter.
    package let firstContact: Bool

    /// A caption from its parts.
    package init(inviter: InviterName, resembles: UserText?, firstContact: Bool) {
        self.inviter = inviter
        self.resembles = resembles
        self.firstContact = firstContact
    }

    /// The caption of `party`.
    package init(_ party: InvitationParty) {
        let known = party.standing.resembles
        self.init(
            inviter: InviterName(party.inviter), resembles: known.map { UserText($0.name ?? $0.user.rawValue) },
            firstContact: !party.standing.sharesConversation)
    }

    /// Whether the bar says more than who sent the invitation.
    package var hasNotes: Bool {
        resembles != nil || firstContact
    }

    /// Who sent it: "Sam Taylor (@sam:example.org) invited you".
    package var caption: String {
        InviterText.invitedYou(inviter)
    }

    /// The warning, when the inviter carries someone else's name or picture.
    package var warning: String? {
        resembles.map { L10n.invitationNotWhoYouKnow(name: InviterText.shortName($0), id: UserText(inviter.user.rawValue)) }
    }

    /// The caption, the warning and the first-contact line, those that apply, in that order.
    package var lines: [String] {
        [caption] + [warning, firstContact ? L10n.invitationFirstContact() : nil].compactMap { $0 }
    }

    /// The lines as the bar draws them: the caption in 14 pt with the name Semibold and the ID in the secondary colour;
    /// the warning after `exclamationmark.triangle.fill` in `warningGlyph`, and the first-contact line, in 13 pt.
    @MainActor
    package func attributed() -> NSAttributedString {
        let label = FabricColor.color(.glassLabel)
        let secondary = FabricColor.color(.glassSecondary)
        let text = NSMutableAttributedString(string: caption, attributes: [.font: FabricFont.font(size: 14, weight: .regular, design: .standard), .foregroundColor: label])
        let whole = caption as NSString
        if let name = InviterText.shownName(of: inviter) {
            let range = whole.range(of: name)
            if range.location != NSNotFound {
                text.addAttribute(.font, value: FabricFont.font(size: 14, weight: .semibold, design: .standard), range: range)
            }
        }
        let id = whole.range(of: inviter.user.rawValue, options: .backwards)
        if id.location != NSNotFound {
            text.addAttribute(.foregroundColor, value: secondary, range: id)
        }
        let note = FabricFont.font(size: 13, weight: .regular, design: .standard)
        if let warning {
            text.append(NSAttributedString(string: "\n"))
            let glyph = NSTextAttachment()
            glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 12))?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [FabricColor.color(.warningGlyph)]))
            text.append(NSAttributedString(attachment: glyph))
            text.append(NSAttributedString(string: " " + warning, attributes: [.font: note, .foregroundColor: label]))
        }
        if firstContact {
            text.append(NSAttributedString(string: "\n" + L10n.invitationFirstContact(), attributes: [.font: note, .foregroundColor: secondary]))
        }
        return text
    }
}

/// A button of the standing bar.
package enum StandingBarButton: Hashable {
    /// Accept the invite.
    case accept
    /// Decline the invite.
    case decline
    /// Block whoever sent the invite, and decline it.
    case block
    /// Ask to join again after a refused request.
    case askAgain
    /// Go to the room that replaced this one, which the account is in.
    case goToNewRoom
    /// Join the room that replaced this one, which the account is not in.
    case joinNewRoom
    /// Send a failed change turning encryption on again.
    case retryEncryption
    /// Keep the room unencrypted after turning encryption on failed.
    case keepUnencrypted
}

/// What the standing bar's buttons do.
package struct RoomStandingActions {
    /// Accepts the invite, and calls the closure it is given once the join ended (joined, refused, not recorded, or no
    /// longer waited for).
    package let accept: (@escaping @MainActor () -> Void) -> Void
    /// Declines the invite.
    package let decline: () -> Void
    /// Asks, then blocks whoever sent the invite and declines it.
    package let block: () -> Void
    /// Opens a refused request's new request under the given button.
    package let askAgain: (NSView) -> Void
    /// Goes to the room that replaced this one, which the account is in; sends nothing.
    package let goToNewRoom: () -> Void
    /// Joins the room that replaced this one and goes there.
    package let joinNewRoom: () -> Void
    /// Sends a failed change turning encryption on again.
    package let retryEncryption: () -> Void
    /// Keeps the room unencrypted after turning encryption on failed.
    package let keepUnencrypted: () -> Void

    /// Actions from their closures.
    package init(
        accept: @escaping (@escaping @MainActor () -> Void) -> Void, decline: @escaping () -> Void, block: @escaping () -> Void = {},
        askAgain: @escaping (NSView) -> Void = { _ in }, goToNewRoom: @escaping () -> Void = {}, joinNewRoom: @escaping () -> Void = {},
        retryEncryption: @escaping () -> Void = {}, keepUnencrypted: @escaping () -> Void = {}
    ) {
        self.accept = accept
        self.decline = decline
        self.block = block
        self.askAgain = askAgain
        self.goToNewRoom = goToNewRoom
        self.joinNewRoom = joinNewRoom
        self.retryEncryption = retryEncryption
        self.keepUnencrypted = keepUnencrypted
    }
}
