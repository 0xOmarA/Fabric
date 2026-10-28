internal import FabricCore
internal import FabricPresentation
internal import FabricUI
internal import FabricVoIP
internal import os

/// The Room menu's call commands and Window › Call Window (ES 1.6.1, 1.6.7, 1.8.8).
///
/// Start Voice Call and Start Video Call are enabled in a shown room with exactly the account's user and one other
/// joined, while no call is placed, answered or held on the account and the account is offered calls (ES 1.4.7: a
/// guest from v1.2; DESIGN 3.29's placing fact); Call Window while the account has a live call.
extension MainWindowController {
    /// Whether the call command `command` applies now.
    func canPerformCall(_ command: MenuCommand) -> Bool {
        guard let session else {
            return false
        }
        switch command {
        case .startVoiceCall, .startVideoCall:
            guard let room = session.shownRoom, case .known(room, .user) = session.callPeer else {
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
        case .showCallWindow: session.calls.reopenWindow(preferring: session.shownRoom)
        default: break
        }
    }

    /// Places a call of `media` in the shown room.
    private func startCall(_ media: FabricVoIP.CallMedia, in session: AccountSession) {
        guard let room = session.shownRoom else {
            return
        }
        let calls = session.calls
        tasks.spawn {
            switch await calls.start(media, in: room) {
            case .placed: break
            case .notOneToOne: Log.voip.notice("a call was asked for in a room that is not one to one")
            case .needsFullAccount: Log.voip.notice("a call was asked for by an account not offered calls")
            case .refused(let refusal): Log.voip.notice("a call was refused: \(String(describing: refusal), privacy: .public)")
            case .captureFailed(let failure): Log.voip.notice("a call's capture failed: \(String(describing: failure), privacy: .public)")
            }
        }
    }

    /// A notification's call action: the room is shown, then the call window opens, or the call is answered or declined.
    func handleCall(_ action: CallAction, call: CallID, in room: RoomId, of session: AccountSession) {
        let calls = session.calls
        tasks.spawn {
            await calls.handle(action, call: call, in: room)
        }
    }
}
