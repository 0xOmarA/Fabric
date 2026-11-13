internal import FabricAPI
internal import Synchronization

/// Request bodies that reach the server a few bytes at a time, as an upload's body crosses a slow link
/// (`MemoryHomeserver.flowBodies(of:)`): a request whose body flows is not received yet, so no route, answer or hold sees
/// it, until the test has moved its last byte (`flowBody(_:of:)`); then it arrives as any request does. Each move tells
/// the request's caller how many body bytes went out (`receive(_:ticket:sent:progress:reply:)`), as URL loading reports a
/// body's bytes leaving, and a caller that gives up while the body still flows cuts it: the server never receives the
/// request, and `bodies` records how far it came. Nothing here waits on time: the body moves only when the test moves it.
///
/// ```swift
/// server.flowBodies(of: RequestPattern(.put, pathPrefix: "/_matrix/media/v3/upload/"))
/// server.flowBody(4_096, of: upload)      // the caller hears 4,096 bytes sent; the server has nothing yet
/// server.flowBody(.rest, of: upload)      // the last byte: the request arrives, and a route stores the file
/// #expect(server.bodies.map(\.end) == [.whole])
/// ```
final class RequestBodyFlows: Sendable {
    /// The rules, the bodies on their way and the record of every body.
    private let state = Mutex(BodyFlowState())

    /// Nothing flows.
    init() {}

    /// Makes the bodies of later requests `match` names flow under the test's control.
    func add(_ match: RequestPattern) {
        state.withLock { $0.rules.append(match) }
    }

    /// Starts the body of `request` flowing when a rule names it and it has a file body: the caller hears its sent counts
    /// through `sent`, and `arrive` runs, outside the lock, once the last byte moved. `false` when the request does not
    /// flow and is received at once.
    func begin(
        _ request: ServerRequest, ticket: ServerTicket, sent: (@Sendable (Int64) -> Void)?, arrive: @escaping @Sendable () -> Void,
        refuse: @escaping @Sendable (ServerReply) -> Void
    ) -> Bool {
        guard case .file(let file) = request.body else {
            return false
        }
        return state.withLock { state in
            guard state.rules.contains(where: { $0.matches(request) }) else {
                return false
            }
            state.flowing[ticket] = FlowingBody(
                index: state.record.count, request: request, size: Int64(clamping: file.byteCount), moved: 0, sent: sent, arrive: arrive, refuse: refuse)
            state.record.append(FlowedBody(path: request.path, size: Int64(clamping: file.byteCount), received: 0, end: .flowing))
            return true
        }
    }

    /// Moves `amount` of every flowing body `match` names; the ones whose last byte moved arrive, in the order they
    /// began.
    func move(_ amount: BodyAmount, of match: RequestPattern) {
        let effects = state.withLock { state -> [BodyEffect] in
            var effects: [BodyEffect] = []
            for (ticket, body) in state.flowing.sorted(by: { $0.value.index < $1.value.index }) where match.matches(body.request) {
                var body = body
                let step: Int64 =
                    switch amount {
                    case .bytes(let count): max(0, min(count, body.size - body.moved))
                    case .rest: body.size - body.moved
                    }
                body.moved += step
                state.record[body.index].received = body.moved
                if body.moved >= body.size {
                    state.flowing[ticket] = nil
                    state.record[body.index].end = .whole
                    effects.append(BodyEffect(sent: body.sent, total: body.moved, then: body.arrive))
                } else {
                    state.flowing[ticket] = body
                    effects.append(BodyEffect(sent: body.sent, total: body.moved, then: nil))
                }
            }
            return effects
        }
        for effect in effects {
            effect.sent?(effect.total)
            effect.then?()
        }
    }

    /// Cuts the body of `ticket` if it still flows (its caller gave up): it never arrives, and its caller gets
    /// `refused(.cancelled)`. `false` when no body of the ticket flows.
    func cut(_ ticket: ServerTicket) -> Bool {
        let body = state.withLock { state -> FlowingBody? in
            guard let body = state.flowing.removeValue(forKey: ticket) else {
                return nil
            }
            state.record[body.index].end = .cut
            return body
        }
        guard let body else {
            return false
        }
        body.refuse(.refused(.cancelled))
        return true
    }

    /// Fails every body still flowing with `fault` (the server stopped).
    func failAll(_ fault: ServerFault) {
        let bodies = state.withLock { state -> [FlowingBody] in
            let bodies = Array(state.flowing.values)
            for body in bodies {
                state.record[body.index].end = .cut
            }
            state.flowing = [:]
            return bodies
        }
        bodies.forEach { $0.refuse(.failed(fault)) }
    }

    /// Every body that flowed, in the order it began, with how far it came.
    var record: [FlowedBody] {
        state.withLock { $0.record }
    }
}

/// How much of a flowing body to move.
package enum BodyAmount: Sendable, Equatable {
    /// This many bytes, at most what is left.
    case bytes(Int64)
    /// Everything left: the request arrives.
    case rest
}

/// One request body that flowed under the test's control, as the server saw it.
package struct FlowedBody: Sendable, Equatable {
    /// The request's path.
    package let path: String
    /// The body's size in bytes.
    package let size: Int64
    /// The bytes that reached the server.
    package var received: Int64
    /// Where it stands.
    package var end: BodyEnd
}

/// Where a flowing body stands.
package enum BodyEnd: Sendable, Equatable {
    /// Bytes are still to come.
    case flowing
    /// The last byte came: the request arrived.
    case whole
    /// Its caller closed the request (or the server stopped) first: the request never arrived.
    case cut
}

/// The state of `RequestBodyFlows`.
private struct BodyFlowState {
    /// The requests whose bodies flow.
    var rules: [RequestPattern] = []
    /// The bodies on their way, by ticket.
    var flowing: [ServerTicket: FlowingBody] = [:]
    /// Every body, in the order it began.
    var record: [FlowedBody] = []
}

/// A body on its way.
private struct FlowingBody: Sendable {
    /// Its place in the record.
    let index: Int
    /// The request.
    let request: ServerRequest
    /// The body's size.
    let size: Int64
    /// The bytes moved so far.
    var moved: Int64
    /// The caller's sent counts.
    let sent: (@Sendable (Int64) -> Void)?
    /// Receives the request once whole.
    let arrive: @Sendable () -> Void
    /// Tells the caller the request ended without arriving.
    let refuse: @Sendable (ServerReply) -> Void
}

/// What a move does outside the lock.
private struct BodyEffect {
    /// The caller's sent counts.
    let sent: (@Sendable (Int64) -> Void)?
    /// The total moved.
    let total: Int64
    /// The arrival of a body made whole.
    let then: (@Sendable () -> Void)?
}

extension MemoryHomeserver {
    /// Makes the bodies of later requests `match` names (with a file body: uploads) reach the server only as the test
    /// moves them (`flowBody(_:of:)`); see `RequestBodyFlows`.
    package func flowBodies(of match: RequestPattern) {
        bodyFlows.add(match)
    }

    /// Moves `amount` of every flowing body `match` names; a body made whole arrives as a request now.
    package func flowBody(_ amount: BodyAmount, of match: RequestPattern) {
        bodyFlows.move(amount, of: match)
    }

    /// Every body that flowed under the test's control, in the order it began, with how far it came and how it ended.
    package var bodies: [FlowedBody] {
        bodyFlows.record
    }

    /// `receive(_:ticket:progress:reply:)` for a caller that also hears its request body's bytes leave: `sent` gets the
    /// total sent each time a flowing body moves (`flowBodies(of:)`). A body that does not flow is received at once,
    /// with no count.
    package func receive(
        _ request: ServerRequest, ticket: ServerTicket, sent: (@Sendable (Int64) -> Void)?, progress: (@Sendable (ServerProgress) -> Void)?,
        reply: @escaping @Sendable (ServerReply) -> Void
    ) {
        let flowing = bodyFlows.begin(
            request, ticket: ticket, sent: sent,
            arrive: { [self] in receive(request, ticket: ticket, progress: progress, reply: reply) },
            refuse: reply)
        if !flowing {
            receive(request, ticket: ticket, progress: progress, reply: reply)
        }
    }
}
