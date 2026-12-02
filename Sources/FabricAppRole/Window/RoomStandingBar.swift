package import AppKit
package import FabricComponents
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
/// disabled along with Decline and Block, so the choices cannot conflict; whatever the standing shows meanwhile keeps that state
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
package final class RoomStandingBar: RoomStatusStrip, ComposerReplacementBar {
    /// The line.
    package var line: NSTextField { caption }
    /// Accept (join the room the invite names): the bar's forward action.
    package let acceptButton = ComposerBarButton(title: AppCopy.acceptInvite, forward: true)
    /// An invitation from a suspected lookalike has a separate, non-primary acceptance control.
    private let acceptRiskButton = ComposerBarButton(title: "Accept Anyway", forward: false)
    /// Decline (reject the invite, which also settles a refused Accept).
    package let declineButton = ComposerBarButton(title: AppCopy.declineInvite, forward: false)
    /// Block… (ignore whoever sent the invite, which hides every invitation they send, and decline it; hostile-input B17).
    package let blockButton = ComposerBarButton(title: L10n.invitationBlock(), forward: false)
    /// Retries only the failed block before attempting the dependent decline.
    private let retryBlockButton = ComposerBarButton(title: InvitationBlockDecision.retryBlockTitle, forward: false)
    /// Declines the invitation after the person explicitly chooses to leave the inviter unblocked.
    private let declineWithoutBlockingButton = ComposerBarButton(title: InvitationBlockDecision.declineWithoutBlockingTitle, forward: false)
    /// Retries only the failed decline.
    private let retryDeclineButton = ComposerBarButton(title: InvitationBlockDecision.retryDeclineTitle, forward: false)
    /// Ask Again (a refused request's new request, written in the popover it opens): the bar's forward action.
    package let askAgainButton = ComposerBarButton(title: FormsCopy.askAgain, forward: true)
    /// Go to New Room (a replaced room's successor the account is in): the bar's forward action, which sends nothing.
    package let goToNewRoomButton = ComposerBarButton(title: L10n.standingGoToNewRoom(), forward: true)
    /// Join New Room (a replaced room's successor the account may join and is not in): the bar's forward action, which
    /// joins it, so its tooltip and VoiceOver help say the people there will see the join.
    package let joinNewRoomButton = ComposerBarButton(title: L10n.standingJoinNewRoom(), forward: true)
    /// Declines an existing request for admission.
    package let cancelRequestButton = ComposerBarButton(title: FormsCopy.cancelRequest, forward: false)
    /// Rejoins a previously held room.
    package let rejoinButton = ComposerBarButton(title: "Rejoin", forward: true)
    /// Joins a public conversation the account reads without having joined it.
    package let joinButton = ComposerBarButton(title: OutsiderCopy.join, forward: true)
    /// Opens the request form for a previously held room.
    package let askToJoinButton = ComposerBarButton(title: L10n.joinLinkAskToJoin(), forward: true)
    /// Forgets the held room through the existing confirmation.
    package let forgetButton = ComposerBarButton(title: L10n.menuForgetConversation(), forward: false)
    /// Drops a removed or banned room locally through the existing confirmation.
    package let removeButton = ComposerBarButton(title: L10n.menuRemoveFromList(), forward: false)
    /// Keep Unencrypted (a failed change turning encryption on, DC 9.4): releases the hold for what is sent afterwards.
    package let keepUnencryptedButton = ComposerBarButton(title: L10n.encryptionChangeKeepUnencrypted(), forward: false)
    /// Try Again (a failed change turning encryption on): sends the change again; the bar's forward action.
    package let retryEncryptionButton = ComposerBarButton(title: L10n.encryptionChangeTryAgain(), forward: true)
    /// What the buttons do.
    private let actions: RoomStandingActions
    /// Hands off the keyboard before an explicit Accept disables every invitation action.
    var beforeAccept: (() -> Void)?
    /// What the bar shows.
    package private(set) var shown = StandingBarContent(line: "", buttons: [])
    /// Whether an Accept pressed on this bar still runs: the bar says "Joining…" and Accept is disabled.
    package private(set) var isAccepting = false
    /// The stable order of the room's actions.
    private var orderedButtons: [(StandingBarButton, ComposerBarButton)] {
        [(.decline, declineButton), (.block, blockButton), (.accept, acceptButton),
         (.declineWithoutBlocking, declineWithoutBlockingButton), (.retryBlock, retryBlockButton), (.retryDecline, retryDeclineButton), (.askAgain, askAgainButton),
         (.cancelRequest, cancelRequestButton), (.forget, forgetButton), (.removeFromList, removeButton),
         (.rejoin, rejoinButton), (.join, joinButton), (.askToJoin, askToJoinButton), (.goToNewRoom, goToNewRoomButton), (.joinNewRoom, joinNewRoomButton),
         (.keepUnencrypted, keepUnencryptedButton), (.retryEncryption, retryEncryptionButton)]
    }

    /// A bar whose buttons do `actions`.
    package init(actions: RoomStandingActions) {
        self.actions = actions
        super.init(font: FabricFont.font(size: RoomStatusStrip.captionFontSize, weight: .regular, design: .standard), ink: FabricColor.color(.glassLabel))
        acceptButton.target = self
        acceptButton.action = #selector(accept(_:))
        acceptRiskButton.target = self
        acceptRiskButton.action = #selector(accept(_:))
        declineButton.target = self
        declineButton.action = #selector(decline(_:))
        blockButton.target = self
        blockButton.action = #selector(block(_:))
        blockButton.hasDestructiveAction = true
        retryBlockButton.target = self
        retryBlockButton.action = #selector(retryBlock(_:))
        retryBlockButton.hasDestructiveAction = true
        declineWithoutBlockingButton.target = self
        declineWithoutBlockingButton.action = #selector(declineWithoutBlocking(_:))
        declineWithoutBlockingButton.hasDestructiveAction = true
        retryDeclineButton.target = self
        retryDeclineButton.action = #selector(retryDecline(_:))
        retryDeclineButton.hasDestructiveAction = true
        askAgainButton.target = self
        askAgainButton.action = #selector(askAgain(_:))
        goToNewRoomButton.target = self
        goToNewRoomButton.action = #selector(goToNewRoom(_:))
        joinNewRoomButton.target = self
        joinNewRoomButton.action = #selector(joinNewRoom(_:))
        joinNewRoomButton.toolTip = L10n.standingJoinNewRoomHelp()
        joinNewRoomButton.setVoiceOverHelp(L10n.standingJoinNewRoomHelp())
        cancelRequestButton.target = self
        cancelRequestButton.action = #selector(cancelRequest(_:))
        rejoinButton.target = self
        rejoinButton.action = #selector(rejoin(_:))
        joinButton.target = self
        joinButton.action = #selector(rejoin(_:))
        askToJoinButton.target = self
        askToJoinButton.action = #selector(requestReentry(_:))
        forgetButton.target = self
        forgetButton.action = #selector(forget(_:))
        removeButton.target = self
        removeButton.action = #selector(removeFromList(_:))
        keepUnencryptedButton.target = self
        keepUnencryptedButton.action = #selector(keepUnencrypted(_:))
        retryEncryptionButton.target = self
        retryEncryptionButton.action = #selector(retryEncryption(_:))
        installControls((orderedButtons.map(\.1) + [acceptRiskButton]).map { button in
            RoomStatusStrip.Control(button) { CGSize(width: button.capsuleWidth, height: ComposerBarButton.height) }
        })
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// What the pane shows below the timeline for `standing`: the composer while joined, not read yet, or for a
    /// standing the bar has nothing to say about; the bar otherwise.
    package static func content(of standing: RoomStanding, canForget: Bool = false, canCancelRequest: Bool = true) -> PaneStanding {
        switch standing {
        case .notRead, .joined, .other:
            .composer
        case .invited(.open(let party?)):
            .bar(StandingBarContent(invitation: InvitationCaption(party), buttons: [.accept, .decline, .block]))
        case .invited(.open(nil)):
            .bar(StandingBarContent(line: AppCopy.invitedLine, buttons: [.accept, .decline]))
        case .invited(.acceptRefused(let refusal)):
            .bar(StandingBarContent(line: GuestCopy.joinRefusal(refusal), buttons: [.decline], refusal: true))
        case .requestRefused(let request):
            .bar(StandingBarContent(line: FormsCopy.requestNotAccepted, buttons: request.askAgain ? [.askAgain] : []))
        case .requestPending:
            .bar(StandingBarContent(line: FormsCopy.requestSent, buttons: canCancelRequest ? [.cancelRequest] : [], pending: true))
        case .banned:
            .bar(StandingBarContent(line: "You were banned from this conversation", buttons: [canForget ? .forget : .removeFromList]))
        case .bannedWithoutHistory:
            .bar(StandingBarContent(line: FormsCopy.banned, buttons: []))
        case .notJoined:
            .bar(StandingBarContent(line: OutsiderCopy.notJoinedLine, buttons: [.join]))
        case .left(let departure, let reentry):
            .bar(StandingBarContent(line: GuestCopy.departureLine(departure), buttons: departureButtons(departure, reentry: reentry, canForget: canForget)))
        case .replaced:
            replacedContent(offering: nil)
        case .readOnly:
            .bar(StandingBarContent(line: L10n.standingReadOnlyLine(), buttons: []))
        case .encryptionChangeFailed:
            // Nothing is sent until the person chooses (DC 9.4): the composer gives its place to the two choices.
            .bar(StandingBarContent(line: L10n.encryptionChangeFailed(), buttons: [.keepUnencrypted, .retryEncryption]))
        }
    }

    /// Holds the list action after a removal and adds at most one permitted way back.
    private static func departureButtons(_ departure: DepartureLine, reentry: HeldRoomReentry, canForget: Bool) -> Set<StandingBarButton> {
        guard !departure.withdrewRequest else {
            return []
        }
        var buttons: Set<StandingBarButton> = []
        if canForget {
            buttons.insert(.forget)
        } else if case .removed = departure.departure {
            buttons.insert(.removeFromList)
        }
        switch reentry {
        case .none: break
        case .rejoin: buttons.insert(.rejoin)
        case .askToJoin: buttons.insert(.askToJoin)
        case .successor: buttons.insert(.goToNewRoom)
        }
        return buttons
    }

    /// What a replaced room's bar shows for `offer` (nil while it is read): Go to New Room where the account is in the new
    /// room, Join New Room where it may join it (a join the people there see, so the button says so), the reason in the
    /// line where it may not, and no button while unknown.
    package static func replacedContent(offering offer: SuccessorOffer?) -> PaneStanding {
        switch offer {
        case .open(let room)?:
            successorLine(room, button: .goToNewRoom)
        case .askToJoin(let link)?:
            successorLine(link.room, button: .goToNewRoom)
        case .join(let link)?:
            successorLine(link.room, button: .joinNewRoom)
        case .caption(.needsInvitation)?:
            .bar(StandingBarContent(line: L10n.standingReplacedInviteOnly(), buttons: []))
        case .caption(.restricted)?, .caption(.guestsNotAllowed)?, .caption(.versionUnsupported)?:
            .bar(StandingBarContent(line: L10n.standingReplacedClosed(), buttons: []))
        case nil:
            .bar(StandingBarContent(line: "This conversation was replaced. Looking up the new room…", buttons: []))
        case .none?:
            .bar(StandingBarContent(line: "This conversation was replaced. The new room is unavailable.", buttons: []))
        }
    }

    private static func successorLine(_ room: RoomId, button: StandingBarButton) -> PaneStanding {
        .bar(StandingBarContent(line: "This conversation was replaced by \(room.rawValue).", buttons: [button]))
    }

    /// An Accept in progress shows "Joining…" and disables the membership choices. Finishing or refusing the join ends the wait.
    package func show(_ content: StandingBarContent) {
        shown = content
        if !content.buttons.contains(.accept) {
            isAccepting = false
        }
        let text = isAccepting ? L10n.timelineWaitingJoin() : content.line
        let invitation = isAccepting ? nil : content.invitation
        let warning = content.invitation?.warning
        acceptRiskButton.toolTip = warning
        acceptRiskButton.setVoiceOverHelp(warning)
        let controls: [NSButton] = orderedButtons.compactMap { action, button in
            guard content.buttons.contains(action) else { return nil }
            return action == .accept && warning != nil ? acceptRiskButton : button
        }
        let glyph: NSImage?
        if content.refusal {
            glyph = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, RoomStatusStrip.refusalMarkSize))?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [FabricColor.color(.glassSecondary)]))
        } else {
            glyph = content.pending ? FabricSymbol.image(SymbolUse(.clock, RoomStatusStrip.pendingMarkSize)) : nil
        }
        let wrapsGuidance = invitation?.hasNotes == true || content.buttons.contains(.decline)
        showCaption(text, styled: invitation?.attributed(), expands: wrapsGuidance, actions: controls,
                    glyph: glyph, actionsEnabled: !isAccepting, refusal: content.refusal || warning != nil)
    }

    /// The held invitation's progress or refusal with only the actions that are still available.
    static func invitationDecision(_ decision: InvitationBlockDecision, canBlock: Bool, canDecline: Bool) -> StandingBarContent {
        var buttons: Set<StandingBarButton> = []
        switch decision {
        case .blocking, .declining:
            break
        case .blockingSlowly:
            if canDecline { buttons.insert(.declineWithoutBlocking) }
        case .blockRefused:
            if canBlock { buttons.insert(.retryBlock) }
            if canDecline { buttons.insert(.declineWithoutBlocking) }
        case .declineRefused(_, _, let reason):
            if canDecline, reason != .serverNoticeRoom { buttons.insert(.retryDecline) }
        }
        return StandingBarContent(line: decision.sentence, buttons: buttons, pending: decision.pending, refusal: !decision.pending)
    }

    /// Accept disables the membership choices until the join settles.
    @objc package func accept(_ sender: Any?) {
        guard !isAccepting else {
            return
        }
        beforeAccept?()
        showAccepting()
        actions.accept { [weak self] in
            self?.endAccepting()
        }
    }

    /// A rebuilt bar keeps the join pending when the room returns before the request settles.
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
        if !isAccepting {
            actions.decline()
        }
    }

    /// Block…: asks first, then ignores the inviter and declines.
    @objc package func block(_ sender: Any?) {
        if !isAccepting {
            actions.block()
        }
    }

    /// Try Again on the failed block.
    @objc private func retryBlock(_ sender: Any?) {
        if shown.buttons.contains(.retryBlock) { actions.retryBlock() }
    }

    /// The separate decision to decline after a refusal to block.
    @objc private func declineWithoutBlocking(_ sender: Any?) {
        if shown.buttons.contains(.declineWithoutBlocking) { actions.declineWithoutBlocking() }
    }

    /// Retries the decline after the block has settled.
    @objc private func retryDecline(_ sender: Any?) {
        if shown.buttons.contains(.retryDecline) { actions.retryDecline() }
    }

    /// Ask Again: the request popover under the button.
    @objc package func askAgain(_ sender: Any?) {
        actions.askAgain(askAgainButton)
    }

    /// Withdraws the current request.
    @objc private func cancelRequest(_ sender: Any?) {
        actions.cancelRequest()
    }

    /// Joins a room whose held facts allow returning.
    @objc private func rejoin(_ sender: Any?) {
        actions.rejoin()
    }

    /// Opens the optional reason field for a new request.
    @objc private func requestReentry(_ sender: Any?) {
        actions.askToJoin(askToJoinButton)
    }

    /// Asks before forgetting held history and server membership.
    @objc private func forget(_ sender: Any?) {
        actions.heldListAction(.forget)
    }

    /// Asks before dropping held history from this Mac.
    @objc private func removeFromList(_ sender: Any?) {
        actions.heldListAction(.removeFromList)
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
    /// Whether the row shows the pending membership mark.
    package let pending: Bool
    /// Whether the finished operation needs its explanation and actions on separate lines.
    package let refusal: Bool

    /// Content from its parts.
    package init(line: String, buttons: Set<StandingBarButton>, pending: Bool = false, refusal: Bool = false) {
        self.line = line
        self.buttons = buttons
        self.pending = pending
        self.refusal = refusal
        invitation = nil
    }

    /// This content without `button`, its line and invitation kept.
    package func without(_ button: StandingBarButton) -> StandingBarContent {
        var buttons = self.buttons
        buttons.remove(button)
        guard let invitation else {
            return StandingBarContent(line: line, buttons: buttons, pending: pending, refusal: refusal)
        }
        return StandingBarContent(invitation: invitation, buttons: buttons)
    }

    /// An invitation's bar, saying who sent it.
    package init(invitation: InvitationCaption, buttons: Set<StandingBarButton>) {
        line = invitation.lines.joined(separator: "\n")
        self.buttons = buttons
        self.invitation = invitation
        pending = false
        refusal = false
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

    /// Resolves the invitation copy and appearance roles for the strip.
    @MainActor
    package func attributed() -> NSAttributedString {
        let warningGlyph = warning == nil ? nil : FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, RoomStatusStrip.invitationWarningSize))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [FabricColor.color(.warningGlyph)]))
        return RoomStatusStrip.invitationCaption(
            caption, name: InviterText.shownName(of: inviter), identifier: inviter.user.rawValue,
            warning: warning, firstContact: firstContact ? L10n.invitationFirstContact() : nil,
            fonts: (
                caption: FabricFont.font(size: RoomStatusStrip.captionFontSize, weight: .regular, design: .standard),
                name: FabricFont.font(size: RoomStatusStrip.captionFontSize, weight: .semibold, design: .standard),
                note: FabricFont.font(size: RoomStatusStrip.invitationNoteFontSize, weight: .regular, design: .standard)
            ),
            inks: (label: FabricColor.color(.glassLabel), secondary: FabricColor.color(.glassSecondary)), warningGlyph: warningGlyph)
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
    /// Try the block again after a refusal.
    case retryBlock
    /// Decline the invitation without another block attempt.
    case declineWithoutBlocking
    /// Try the outstanding decline again.
    case retryDecline
    /// Ask to join again after a refused request.
    case askAgain
    /// Withdraw an awaiting request.
    case cancelRequest
    /// Join a room the account left or was removed from.
    case rejoin
    /// Join a public room the account reads without having joined it.
    case join
    /// Open the request form for the held room.
    case askToJoin
    /// Ask to forget held history and membership.
    case forget
    /// Ask to remove the held conversation from this Mac.
    case removeFromList
    /// Go to the room that replaced this one, which the account is in or can preview.
    case goToNewRoom
    /// Join the room that replaced this one, which the account is not in.
    case joinNewRoom
    /// Send a failed change turning encryption on again.
    case retryEncryption
    /// Keep the room unencrypted after turning encryption on failed.
    case keepUnencrypted
}

/// The held-room cleanup routes shared with the sidebar.
package enum HeldRoomListAction: Equatable {
    /// The server and this Mac forget the held conversation.
    case forget
    /// Drop the held conversation from this Mac.
    case removeFromList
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
    /// Retries the unsuccessful block.
    let retryBlock: () -> Void
    /// Declines the invitation without blocking its sender.
    let declineWithoutBlocking: () -> Void
    /// Retries the unsuccessful decline.
    let retryDecline: () -> Void
    /// Opens a refused request's new request under the given button.
    package let askAgain: (NSView) -> Void
    /// Withdraws a pending request.
    package let cancelRequest: () -> Void
    /// Rejoins the held room.
    package let rejoin: () -> Void
    /// Opens a new request for the held room.
    package let askToJoin: (NSView) -> Void
    /// Invokes the same confirmation as its sidebar row.
    package let heldListAction: (HeldRoomListAction) -> Void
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
        retryBlock: @escaping () -> Void = {}, declineWithoutBlocking: @escaping () -> Void = {}, retryDecline: @escaping () -> Void = {},
        askAgain: @escaping (NSView) -> Void = { _ in }, goToNewRoom: @escaping () -> Void = {}, joinNewRoom: @escaping () -> Void = {},
        cancelRequest: @escaping () -> Void = {}, rejoin: @escaping () -> Void = {}, askToJoin: @escaping (NSView) -> Void = { _ in },
        heldListAction: @escaping (HeldRoomListAction) -> Void = { _ in }, retryEncryption: @escaping () -> Void = {}, keepUnencrypted: @escaping () -> Void = {}
    ) {
        self.accept = accept
        self.decline = decline
        self.block = block
        self.retryBlock = retryBlock
        self.declineWithoutBlocking = declineWithoutBlocking
        self.retryDecline = retryDecline
        self.askAgain = askAgain
        self.goToNewRoom = goToNewRoom
        self.joinNewRoom = joinNewRoom
        self.cancelRequest = cancelRequest
        self.rejoin = rejoin
        self.askToJoin = askToJoin
        self.heldListAction = heldListAction
        self.retryEncryption = retryEncryption
        self.keepUnencrypted = keepUnencrypted
    }
}
