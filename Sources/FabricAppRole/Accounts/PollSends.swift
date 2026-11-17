package import FabricCore
package import FabricPresentation
internal import FabricRuntime
package import FabricSync
internal import FabricWork
internal import os

/// Starts a poll the composer's poll editor wrote (DESIGN.md C44, C57 Add menu › Poll; MSC3381), placed as the composer's
/// text would be: a reply, a thread. The poll goes on the room's lane like any message, in the spelling
/// `SendRoomEventCommand.pollStart` writes, encrypted in an encrypted room.
///
/// ```swift
/// let outcome = await PollSends(sends: surface.sends, fallback: fallback, capabilities: capabilities).send(poll, in: room, placement: placement)
/// ```
package struct PollSends {
    /// The account's send path.
    private let sends: SendSubmitter
    /// Reads a thread's latest message for a poll started in the thread.
    private let fallback: any ThreadFallbackReading
    /// What the account may do.
    private let capabilities: LiveCapabilities

    /// Sends through `sends` for an account of `capabilities`, reading thread fallbacks with `fallback`.
    package init(sends: SendSubmitter, fallback: any ThreadFallbackReading, capabilities: LiveCapabilities) {
        self.sends = sends
        self.fallback = fallback
        self.capabilities = capabilities
    }

    /// Starts `poll` in `room` placed as `placement` says.
    package func send(_ poll: PollStartDraft, in room: RoomId, placement: MessagePlacement) async -> PlacedSendOutcome {
        guard capabilities.offers(.poll) else {
            return .needsFullAccount(.poll)
        }
        let relation = placement.relation(fallback: await PlacedSendRelation.fallback(of: placement, in: room, reading: fallback))
        do throws(CommandSubmitFailure) {
            _ = try await sends.submit(try SendRoomEventCommand.pollStart(room: room, poll: poll, relation: relation), origin: .ui)
            return .sent
        } catch {
            Log.ui.error("a poll could not be recorded: \(cases: error)")
            return .notRecorded(StoreUnavailability(error))
        }
    }
}
