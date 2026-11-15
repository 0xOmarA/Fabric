internal import FabricCore
internal import FabricStore
internal import FabricWork
internal import FabricUI

/// The presses that record a command in the account's inbox and change nothing on screen until its echo: each one
/// that the inbox refuses (a full disk, the sealing key not available now, a busy or fenced store) is said, never only
/// logged, through `PressRecording`.
nonisolated enum RecordedPress: String, Sendable, CaseIterable {
    /// The standing bar's Accept.
    case acceptInvite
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
            Log.ui.error("a press's command could not be recorded: \(cases: press), \(cases: error)")
            inform(refusal)
            return nil
        }
    }
}

/// The standing bar's Accept after its press: the join recorded (`PressRecording`, so a refusal of the inbox is said),
/// then followed until it is decided, joined or refused (a refusal shows in the bar itself, from the standing's
/// `acceptRefused`), or nobody waits any more; `ended` is called once, whichever way it ends, so the bar's "Joining…"
/// never outlives the join.
@MainActor
enum InviteAcceptance {
    /// Records the join with `submit`, follows it with `follow` and calls `ended` once it is decided or refused.
    static func run(
        submit: () async throws(CommandSubmitFailure) -> IntentID, follow: (IntentID) async -> JoinWatchEnd, inform: (String) -> Void,
        ended: () -> Void
    ) async {
        defer {
            ended()
        }
        guard let intent = await PressRecording.record(.acceptInvite, inform: inform, submit) else {
            return
        }
        _ = await follow(intent)
    }
}
