internal import FabricCore
internal import FabricStore
internal import FabricWork
internal import FabricUI

/// The presses that record a command in the account's inbox and change nothing on screen until its echo: each one
/// that the inbox refuses (a full disk, the sealing key not available now, a busy or fenced store) is said, never only
/// logged, through `PressRecording`. A control that moved before the echo is drawn again from what is true.
nonisolated enum RecordedPress: String, Sendable, CaseIterable {
    /// The standing bar's Accept.
    case acceptInvite
    /// A reaction pill, or an emoji of the hover bar or the reaction picker.
    case reaction
    /// Mark as Read, from the Conversation menu or a conversation's menu in the list.
    case markRead
    /// Mark as Unread, from the same menus.
    case markUnread
    /// Hide Alerts or Show Alerts.
    case alerts
    /// Move to Low Priority or out of it.
    case lowPriority
    /// A notification level, from the header's bell or the details.
    case notificationLevel
    /// The details' "Send message keys to".
    case keySharing
    /// Delete on a sent message.
    case deleteMessage
    /// Try Again on an unsent message.
    case tryAgain
    /// Delete Message on an unsent message.
    case deleteUnsent
    /// Block on a member.
    case block
    /// Unblock on a member.
    case unblock
    /// Show When I'm Online from the account menu.
    case showOnline
}

/// A press's command, recorded in the account's inbox or said: the one place a window control that submits a command
/// handles the inbox refusing it, so no control forgets to say it. A refusal is logged with the press's name and said
/// in the sentence Pin, Leave and the room forms use ("Fabric could not save this on your Mac.").
///
/// ```swift
/// guard let receipt = await PressRecording.record(.acceptInvite, inform: inform, { () throws(CommandSubmitFailure) in try await actions.accept(room) }) else { return }
/// ```
@MainActor
enum PressRecording {
    /// What a refused press says.
    static var refusal: String {
        RoomAdminCopy.failure(.storage)
    }

    /// Runs `write`, the press's command; when the inbox refuses it, logs it as `press`'s and says `refusal` through
    /// `inform`. Returns the write's value, nil when it was refused.
    @discardableResult
    static func record<Value>(
        _ press: RecordedPress, inform: (String) -> Void, _ write: () async throws(CommandSubmitFailure) -> Value
    ) async -> Value? {
        do {
            return try await write()
        } catch {
            refused(press, error, inform: inform)
            return nil
        }
    }

    /// A press whose write reported `failure` as a value rather than throwing it: logged as `press`'s and said.
    static func refused<Failure: Sendable>(_ press: RecordedPress, _ failure: Failure, inform: (String) -> Void) {
        Log.ui.error("a press's command could not be recorded: \(cases: press), \(cases: failure)")
        inform(refusal)
    }

    /// A notification change the bell, a menu or the details reported as not made: logged as `press`'s and said in the
    /// server's words when the server refused it or the request failed, as a refused write on the Mac otherwise
    /// (`NotificationCopy.conversationChangeFailed`).
    static func refused(_ press: RecordedPress, _ failure: NotificationSettingsFailure, inform: (String) -> Void) {
        Log.ui.error("a press's notification change was not made: \(cases: press), \(cases: failure)")
        inform(NotificationCopy.conversationChangeFailed(failure, storage: refusal))
    }

    /// A press whose write reported only that it was not recorded: logged as `press`'s and said.
    static func refused(_ press: RecordedPress, inform: (String) -> Void) {
        Log.ui.error("a press's command could not be recorded: \(cases: press)")
        inform(refusal)
    }
}

/// The standing bar's Accept after its press: the join recorded (`PressRecording`, so a refusal of the inbox is said),
/// then followed until it is decided, joined or refused (a refusal shows in the bar itself, from the standing's
/// `acceptRefused`), or nobody waits any more; `ended` is called once, whichever way it ends, so the bar's "Joining…"
/// never outlives the join.
@MainActor
enum InviteAcceptance {
    /// Records and follows the join, returning its outcome and calling `ended` even when recording fails.
    @discardableResult
    static func run(
        submit: () async throws(CommandSubmitFailure) -> IntentID, follow: (IntentID) async -> JoinWatchEnd, inform: (String) -> Void,
        ended: () -> Void
    ) async -> JoinWatchEnd? {
        defer {
            ended()
        }
        guard let intent = await PressRecording.record(.acceptInvite, inform: inform, submit) else {
            return nil
        }
        return await follow(intent)
    }
}
