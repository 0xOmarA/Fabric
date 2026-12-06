package import FabricCore
internal import FabricStore
package import FabricWork
internal import Synchronization

/// The sends this process submitted that the store may not show yet (DC 12.8, backbone 4.2): the echo renders
/// from here in the same frame as the user's action, before the inbox commit returns, so it waits neither for a
/// sync transaction nor for a power-safe flush (attack R1-P7).
///
/// An entry lives only while its inbox write runs: once the commit returns, the inbox row carries the echo (and
/// after import the `outgoing` row), and a failed write gives the composer its text back (ES 1.8.6). The repository
/// merges the three sources by transaction ID, so nothing flickers, and an item cancelled or reconciled in the store
/// never lingers as an in-memory ghost.
///
/// ```swift
/// let submissions = OutgoingSubmissions()
/// let receipt = try await SendSubmitter(submitter: inbox, submissions: submissions).submit(send, origin: .ui)
/// ```
package final class OutgoingSubmissions: Sendable {
    /// Entries by transaction ID, with the order they were submitted in.
    private let state = Mutex(SubmissionState())

    /// No submissions.
    package init() {}

    /// Records a submission before its inbox write starts; one already recorded keeps its place.
    func record(_ send: SendRoomEventCommand) {
        state.withLock { state in
            guard state.items[send.transaction] == nil else { return }
            state.next &+= 1
            state.items[send.transaction] = SubmittedSend(command: send, order: state.next)
        }
    }

    /// Forgets a submission once its inbox write ended, committed or failed.
    func forget(_ transactions: some Sequence<TransactionId>) {
        state.withLock { state in
            transactions.forEach { state.items[$0] = nil }
        }
    }

    /// Every submission, of every room, in the order they were made.
    func all() -> [SubmittedSend] {
        state.withLock { state in state.items.values.sorted { $0.order < $1.order } }
    }

    /// The submissions into `room`, in the order they were made.
    func items(in room: RoomId) -> [SubmittedSend] {
        state.withLock { state in state.items.values.filter { $0.command.room == room }.sorted { $0.order < $1.order } }
    }
}

/// Submits sends with their echo (DC 12.8): the in-memory submission first, then the inbox commit; a failed
/// commit removes the echo again, and the producer restores the composer with the error.
package struct SendSubmitter: Sendable {
    /// The inbox submitter.
    private let submitter: any CommandSubmitter
    /// This process's echoes.
    private let submissions: OutgoingSubmissions

    /// A submitter over `submitter`, recording echoes in `submissions`.
    package init(submitter: any CommandSubmitter, submissions: OutgoingSubmissions) {
        self.submitter = submitter
        self.submissions = submissions
    }

    /// Records the echo of `send` ahead of its submit, so the timeline can draw it while the draft and inbox writes run;
    /// the submit that follows forgets it once its inbox write ends.
    package func announceEcho(_ send: SendRoomEventCommand) {
        submissions.record(send)
    }

    /// Records the echo, then durably records the command.
    package func submit(_ send: SendRoomEventCommand, origin: CommandOrigin) async throws(CommandSubmitFailure) -> CommandReceipt {
        try await submit(send, importing: send, origin: origin)
    }

    /// Keeps the same immediate echo and room queue when an account-owned command wraps a send with local state.
    package func submit<Payload: CommandPayload>(_ send: SendRoomEventCommand, importing payload: Payload, origin: CommandOrigin)
        async throws(CommandSubmitFailure) -> CommandReceipt
    {
        let command: Command
        do {
            command = try Command(payload, lane: send.queue, origin: origin)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "the send command declares invalid payload versions")))
        }
        submissions.record(send)
        defer { submissions.forget([send.transaction]) }
        return try await submitter.submit(command)
    }
}

/// One submission of this process.
struct SubmittedSend: Sendable, Equatable {
    /// The command.
    let command: SendRoomEventCommand
    /// The order it was submitted in.
    let order: Int64
}

/// The submissions and their counter.
private struct SubmissionState: Sendable {
    /// The last order handed out.
    var next: Int64 = 0
    /// Entries by transaction ID.
    var items: [TransactionId: SubmittedSend] = [:]
}
