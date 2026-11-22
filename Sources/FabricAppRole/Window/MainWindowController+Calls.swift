internal import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricPresentation
package import FabricUI
internal import FabricStrings
internal import FabricVoIP
internal import os

/// The Conversation menu's call items, the toolbar's Call menu [D26] and Window › Call Window (DESIGN.md 3.29, ES 1.6.1,
/// 1.6.7).
///
/// Start Video Call, Start Voice Call and Share My Screen… are drawn where 3.29's placing fact holds (`ConversationMenuRules`);
/// the three are enabled in a shown room with exactly the account's user and one other joined, while no call is placed,
/// answered or held on the account and the account is offered calls (ES 1.4.7: a guest from v1.2); Call Window while
/// the account has a live call. Share My Screen… shows the system's picker and places a call sharing what the user chose
/// (3.25.6, CR-W14-24): the privacy setting's refusal asks to open System Settings, any other failure says "Couldn't
/// share your screen", and neither places a call.
extension MainWindowController {
    /// Binds actions to the same live call controls that the current window draws.
    func installCallShortcuts(in dispatcher: ShortcutDispatcher) {
        dispatcher.register(
            SearchCallFileShortcuts.toggleCall, isEnabled: { [weak self] in self?.conversationCallShortcut() != nil }, repetition: .singlePress,
            perform: { [weak self] in self?.conversationCallShortcut()?() })
        for (command, control) in CallViewController.shortcutControls where command.scope == .call {
            dispatcher.register(
                command, isInScope: { [weak self] in self?.currentCallControl != nil },
                isEnabled: { [weak self] in self?.currentCallControl?.content.state(of: control)?.isEnabled == true }, repetition: .singlePress,
                perform: { [weak self] in self?.currentCallControl?.perform(control) })
        }
    }

    /// The shown account's active call controls, or the only other account's active call controls.
    private var currentCallControl: CallViewController? {
        if let session, let shown = callControl(of: session) { return shown }
        let others = openedSessions().filter { $0 !== session }.compactMap(callControl(of:))
        return others.count == 1 ? others.first : nil
    }

    /// A session's visible or minimized panel for the call it is following.
    private func callControl(of session: AccountSession) -> CallViewController? {
        let calls = session.calls
        guard let active = calls.coordinator.inCallItem, active.label != .join else {
            return nil
        }
        return calls.coordinator.window(for: active.room)?.callViewController
    }

    /// The existing start, join or leave action offered for the shown conversation.
    private func conversationCallShortcut() -> (() -> Void)? {
        guard let session, let room = session.shownRoom, lockedSlots.state == .active else {
            return nil
        }
        let calls = session.calls
        let coordinator = calls.coordinator
        if coordinator.ringingRooms.contains(room), let ringing = calls.live[room]?.call.call {
            guard coordinator.response(for: room).answer.isEnabled else {
                return nil
            }
            return { self.handleCall(.answer, call: ringing, in: room, of: session) }
        }
        if coordinator.capsule?.room == room {
            return { coordinator.capsulePressed(.hangUp) }
        }
        if let controller = coordinator.window(for: room)?.callViewController,
            controller.content.state(of: .hangUp)?.isEnabled == true
        {
            return { controller.perform(.hangUp) }
        }
        guard canPerform(.startVoiceCall) else {
            return nil
        }
        return { self.perform(.startVoiceCall) }
    }

    /// Whether the call command `command` applies now. Answer Call and Decline Call apply to the call `ringingCall()`
    /// names, whatever the window shows, so the keyboard reaches a ring from anywhere in the app, and each is enabled
    /// exactly when that call's own button would act: the ring mirror's Join or Not Now and the header's Join pill, all
    /// three read from one rule (`RingResponse`), so an account that cannot send is offered neither.
    func canPerformCall(_ command: MenuCommand) -> Bool {
        switch command {
        case .answerCall: return ringingCall()?.response.answer.isEnabled == true
        case .declineCall: return ringingCall()?.response.decline.isEnabled == true
        default: break
        }
        guard let session else {
            return false
        }
        switch command {
        case .startVoiceCall, .startVideoCall, .shareMyScreen:
            // A peer that could not be read leaves the command offered: the press reads the members again and says why
            // when that fails too, rather than a disabled button with no word.
            guard menuRules.isEnabled(command), let room = session.shownRoom, case .known(room, let peer) = session.callPeer, peer != .notOneToOne else {
                return false
            }
            return session.calls.offersCalls && session.calls.live[room] == nil && !session.calls.hasActiveCall
        case .showCallWindow:
            return !session.calls.live.isEmpty
        default:
            return false
        }
    }

    /// Carries out the call command `command`.
    func performCall(_ command: MenuCommand) {
        guard let session else {
            return
        }
        switch command {
        case .startVoiceCall: startCall(.voice, in: session)
        case .startVideoCall: startCall(.video, in: session)
        case .shareMyScreen: shareScreen(in: session)
        case .showCallWindow: session.calls.reopenWindow(preferring: session.shownRoom)
        case .answerCall: answerRingingCall(.answer)
        case .declineCall: answerRingingCall(.decline)
        default: break
        }
    }

    /// The call ringing for the user that Answer Call and Decline Call act on, with its account and what it offers
    /// (`CallSurfaceCoordinator.response(for:)`): the shown account's call in the shown conversation first, then the
    /// shown account's, then another signed-in account's, each in room order. Both items name the same call, and each is
    /// enabled only where that call's button would act. Only accounts offered calls ring (ES 1.4.7).
    func ringingCall() -> (session: AccountSession, room: RoomId, call: CallID, response: RingResponse)? {
        var sessions = session.map { [$0] } ?? []
        sessions += openedSessions().filter { opened in !sessions.contains { $0 === opened } }
        for session in sessions where session.calls.offersCalls {
            let coordinator = session.calls.coordinator
            let rooms = coordinator.ringingRooms
            let preferred = session.shownRoom.flatMap { rooms.contains($0) ? $0 : nil }
            for room in [preferred].compactMap(\.self) + rooms {
                if let call = session.calls.live[room]?.call.call {
                    return (session, room, call, coordinator.response(for: room))
                }
            }
        }
        return nil
    }

    /// Window › Answer Call and Decline Call: answers or declines the call `ringingCall` names, as the ring mirror's
    /// Join and Not Now do, as work of its account's scope, and only where the rule offers that button enabled now.
    /// Answering opens the call window; neither changes the main window's account or conversation.
    private func answerRingingCall(_ action: CallAction) {
        guard let ringing = ringingCall(), ringing.response.button(for: action == .answer ? .answer : .decline).isEnabled else {
            return
        }
        handleCall(action, call: ringing.call, in: ringing.room, of: ringing.session)
    }

    /// The call button as the header and the profile panel draw it: the call rule's item, and while the rule offers a
    /// call, enabled only once the press's own facts are in too (`canPerformCall`: who the call would go to, read after the
    /// conversation opens, and the account's calls), drawn disabled until then. A click right after a conversation opens
    /// therefore meets a button that shows it cannot place a call yet, never one that drops the press.
    package var drawnCallItem: CallToolbarItem {
        let item = menuRules.callItem
        guard case .menu(.enabled) = item, !canPerformCall(.startVoiceCall) else {
            return item
        }
        return .menu(.disabled)
    }

    /// Follows whether `session`'s account is offered calls, which changes without the shown conversation changing (its
    /// server facts or registry row read again, a guest upgrading, ES 1.4.7): the header's call button is drawn from the
    /// call rule, which reads it, so the button never offers a press the rule then refuses.
    func followCallCapability(of session: AccountSession) {
        _ = withObservationTracking {
            session.capabilities.availability(of: .placeCall)
        } onChange: { [weak self, weak session] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak session] in
                    guard let self, let session, self.session === session else {
                        return
                    }
                    self.refreshShell()
                    self.followCallCapability(of: session)
                }
            }
        }
    }

    /// Tells the person why the call button's press placed no call, in the words the window has for the call rule's
    /// reason: a guest that is not offered calls, another call under way, no network. Every other refusal (the room is
    /// not one to one, its power levels refuse the invite, its state is not read yet) is shown by the button itself,
    /// which the press redrew hidden or disabled, as the rule now reads.
    func explainRefusedCall(_ rules: ConversationMenuRules) {
        if rules.facts.capabilities.availability(of: .placeCall) == .needsFullAccount {
            explainNeedsFullAccount(.placeCall)
        } else if case .elsewhere = rules.facts.calls {
            session?.ui.inform(L10n.callAnotherCallReason(), on: window)
        } else if rules.facts.connection == .offline {
            session?.ui.inform(BannerCopy.text(of: .offline), on: window)
        }
    }

    /// A missed call's Call Back, once its room is shown: places a voice call there as Start Voice Call does, every refusal
    /// said in the window's words (`callStartEnded`), so the button does what its name says or says why it did not.
    func callBack(in session: AccountSession) {
        startCall(.voice, in: session)
    }

    /// Places a call of `media` in the shown room, as work of the account's scope: the account's departure cancels it,
    /// and its calls place nothing once it left.
    private func startCall(_ media: FabricVoIP.CallMedia, in session: AccountSession) {
        guard let room = session.shownRoom else {
            Log.voip.notice("a call was asked for with no conversation shown")
            return
        }
        let calls = session.calls
        session.ui.spawn { [weak self] ui in
            let outcome = await calls.start(media, in: room)
            guard ui.isLive else {
                return
            }
            self?.callStartEnded(outcome, in: room)
        }
    }

    /// A call the window asked for (the header's button, Conversation › Start Voice Call or Start Video Call) ended
    /// with `outcome`: every refusal is logged and said in the window's words (a guest is not offered calls; another
    /// call is under way; the room stopped being one to one; its power levels now refuse the invite; the call could not
    /// start here), or shown by bringing the room's own call forward when it already has one; the header is redrawn as
    /// the call rule now reads. A press never ends without a word (3.25.1): a VoiceOver user hears why no window came.
    package func callStartEnded(_ outcome: CallStartOutcome, in room: RoomId) {
        switch outcome {
        case .placed:
            return
        case .notOneToOne:
            Log.voip.notice("a call was asked for in a room that is not one to one")
            session?.ui.inform(L10n.callNotOneToOne(), on: window)
        case .peerUnreadable:
            Log.voip.notice("a call was asked for in a room whose members could not be read")
            session?.ui.inform(L10n.callPeerUnreadable(), on: window)
        case .needsFullAccount:
            Log.voip.notice("a call was asked for by an account not offered calls")
            explainNeedsFullAccount(.placeCall)
        case .belowInviteLevel:
            Log.voip.notice("a call was asked for in a room whose power levels refuse the invite")
            session?.ui.inform(L10n.callBelowInviteLevel(), on: window)
        case .refused(let refusal):
            Log.voip.notice("a call was refused: \(cases: refusal)")
            switch refusal {
            case .anotherCallActive: session?.ui.inform(L10n.callAnotherCallReason(), on: window)
            case .sessionInRoom: session?.calls.reopenWindow(preferring: room)
            case .identifierUnavailable: session?.ui.inform(L10n.callNotStarted(), on: window)
            }
        case .captureFailed(let failure):
            Log.voip.notice("a call's capture failed: \(cases: failure)")
            session?.ui.inform(L10n.callNotStarted(), on: window)
        case .accountLeft:
            Log.voip.notice("a call was not placed: its account left")
            return
        }
        refreshShell()
    }

    /// Places a call sharing the screen or window the user picks in the shown room (3.25.6): a refusal by the system's
    /// privacy setting asks on this window to open System Settings, any other failure tells the user "Couldn't share your
    /// screen"; the call window opens by itself once the call is placed. It is work of the account's scope: an account
    /// that leaves while the picker is up places no call, captures nothing and is told nothing.
    private func shareScreen(in session: AccountSession) {
        guard let room = session.shownRoom else {
            return
        }
        let calls = session.calls
        session.ui.spawn { [weak self] ui in
            let outcome = await calls.placeBySharing(in: room)
            guard ui.isLive else {
                return
            }
            self?.shareEnded(outcome)
        }
    }

    /// Share My Screen… ended with `outcome`: the alert it asks for, if any.
    private func shareEnded(_ outcome: ShareChange) {
        switch outcome {
        case .done, .cancelled:
            return
        case .refusedAccess:
            let question = Confirmation(message: L10n.callScreenAccessTitle(), detail: L10n.callScreenAccessDetail(), confirmTitle: L10n.callOpenSystemSettings())
            let settings = parts.systemSettings
            parts.prompts.confirm(question, on: window) { answer in
                guard answer == .confirmed else {
                    return
                }
                settings.open(.screenRecordingPrivacy)
            }
        case .failed:
            parts.prompts.inform(L10n.callShareFailed(), on: window)
        }
    }

    /// The call window's name capsule (DESIGN.md 3.25.4): shows the call's conversation, switching the window's account
    /// first when it shows another, and brings the window forward, placed first on the display the run asks for
    /// (`bringForward()`), as Slack's "Go to" does.
    func showCallConversation(_ room: RoomId, of account: AccountKey) {
        navigate(to: .room(account, .room(room), via: []))
        bringForward()
    }

    /// Places every account's ring mirror where the window now lets it sit.
    func placeRingMirrors(at anchor: RingMirrorAnchor? = nil) {
        var sessions = openedSessions()
        if let session, !sessions.contains(where: { $0 === session }) {
            sessions.append(session)
        }
        for session in sessions {
            session.calls.coordinator.placeRings(at: anchor)
        }
    }

    /// A notification's call action: the room is shown, then the call window opens, or the call is answered or declined,
    /// as work of the account's scope, so an account that leaves meanwhile answers nothing.
    func handleCall(_ action: CallAction, call: CallID, in room: RoomId, of session: AccountSession) {
        let calls = session.calls
        session.ui.spawn { [weak self] ui in
            guard case .inviteUnreadable = await calls.handle(action, call: call, in: room), ui.isLive, let self else {
                return
            }
            ui.inform(L10n.callInviteUnreadable(), on: self.window)
        }
    }
}
