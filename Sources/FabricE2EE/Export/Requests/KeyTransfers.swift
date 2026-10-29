package import FabricCore
package import Foundation
internal import Synchronization

/// The user's key export and import requests (EI 1.31), waiting for and being worked on by `e2ee.exportKeys` and
/// `e2ee.importKeys`.
///
/// A request holds a passphrase, which must never be persisted, so requests live in memory only: an app that
/// quits mid-transfer simply has the user start again (both jobs are `appOnly` user commands). Requests run one
/// at a time in submission order; each ends with an outcome the UI reads by ticket or receives from
/// `completions`.
///
/// ```swift
/// let ticket = transfers.submit(KeyExportRequest(destination: url, passphrase: passphrase))
/// for await completion in transfers.completions { ... }
/// ```
package final class KeyTransfers<Request: Sendable, Outcome: Sendable>: Sendable {
    /// Waiting and finished requests.
    private let state = Mutex(KeyTransferState<Request, Outcome>())
    /// Where finished requests are announced.
    private let announce: TrackedStream<KeyTransferCompletion<Outcome>>.Continuation
    /// Every finished request, in order: a `TrackedStream` (backbone 3.7), so a tracked reader waiting for the next
    /// completion is parked.
    package let completions: TrackedStream<KeyTransferCompletion<Outcome>>

    /// An empty queue.
    package init() {
        let pair = TrackedStream<KeyTransferCompletion<Outcome>>.makeStream(bufferingPolicy: .unbounded)
        completions = pair.stream
        announce = pair.continuation
    }

    /// Queues `request`; the caller wakes the job drain.
    package func submit(_ request: Request) -> KeyTransferTicket {
        let ticket = KeyTransferTicket()
        state.withLock { $0.waiting.append(KeyTransferEntry(ticket: ticket, request: request)) }
        return ticket
    }

    /// The status of the request behind `ticket`.
    package func status(of ticket: KeyTransferTicket) -> KeyTransferStatus<Outcome> {
        state.withLock { state in
            if let outcome = state.finished[ticket] {
                return .finished(outcome)
            }
            return state.waiting.contains { $0.ticket == ticket } ? .waiting : .unknown
        }
    }

    /// The oldest waiting request.
    func current() -> KeyTransferEntry<Request>? {
        state.withLock { $0.waiting.first }
    }

    /// Ends the request behind `ticket` with `outcome`.
    func finish(_ ticket: KeyTransferTicket, with outcome: Outcome) {
        state.withLock { state in
            state.waiting.removeAll { $0.ticket == ticket }
            state.finished[ticket] = outcome
        }
        announce.yield(KeyTransferCompletion(ticket: ticket, outcome: outcome))
    }
}

/// The handle of one request.
package struct KeyTransferTicket: Sendable, Hashable {
    /// A random identity.
    private let id = UUID()

    /// A new ticket.
    init() {}
}

/// Where a request stands.
package enum KeyTransferStatus<Outcome: Sendable>: Sendable {
    /// Waiting or being worked on.
    case waiting
    /// Finished with this outcome.
    case finished(Outcome)
    /// No request with this ticket was submitted to this queue.
    case unknown
}

/// A finished request.
package struct KeyTransferCompletion<Outcome: Sendable>: Sendable {
    /// Its ticket.
    package let ticket: KeyTransferTicket
    /// Its outcome.
    package let outcome: Outcome
}

/// One waiting request.
struct KeyTransferEntry<Request: Sendable>: Sendable {
    /// Its ticket.
    let ticket: KeyTransferTicket
    /// The request.
    let request: Request
}

/// The queue's state behind its lock.
private struct KeyTransferState<Request: Sendable, Outcome: Sendable>: Sendable {
    /// Requests not finished yet, oldest first.
    var waiting: [KeyTransferEntry<Request>] = []
    /// Finished requests' outcomes.
    var finished: [KeyTransferTicket: Outcome] = [:]
}

/// A key export the user asked for: where to write it and the passphrase protecting it.
package struct KeyExportRequest: Sendable, CustomReflectable {
    /// The file chosen in the save panel.
    package let destination: URL
    /// The passphrase.
    package let passphrase: Passphrase

    /// A request from its parts.
    package init(destination: URL, passphrase: Passphrase) {
        self.destination = destination
        self.passphrase = passphrase
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A key import the user asked for: which file and the passphrase protecting it.
package struct KeyImportRequest: Sendable, CustomReflectable {
    /// The file chosen in the open panel.
    package let source: URL
    /// The passphrase.
    package let passphrase: Passphrase

    /// A request from its parts.
    package init(source: URL, passphrase: Passphrase) {
        self.source = source
        self.passphrase = passphrase
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}
