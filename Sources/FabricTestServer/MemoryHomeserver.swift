package import FabricAPI
package import FabricCore
import FabricJSON
package import FabricTestTime
internal import Synchronization

/// A homeserver in the test process, on a manual clock of its own (docs/TESTING.md 2, "Servers"; ES 1.13).
///
/// Every request parks until something answers it: the test (`answer`, `fail`, an outcome queued with `enqueue` or a
/// standing `answerAlways`), a stateful route (`addRoute`), a stimulus (`update`), or the long-poll rule. A parked
/// request is a tracked wait of the task that sent it, so `ManualTimeSource.settle()` returns while it is parked and
/// nothing resolves it but a stimulus: an unanswered request stays parked however far other clocks move.
///
/// `/sync` is a FIFO long poll: `answer(.sync, ...)` answers the oldest parked one, and a `/sync` with a `since` that
/// nothing answers gets an empty answer keeping `next_batch` at `since` when the server clock passes its `timeout`
/// (at once for a timeout of 0). The deadline is a sleeper on the server clock (`time`), so an advance of the server
/// clock by twenty poll periods answers exactly twenty long polls. A `/sync` without `since` is an initial sync: the
/// account's state is the test's to script, so it parks until answered.
///
/// The request log keeps every request in arrival order with what became of it (`exchanges`), for exact counts; a test
/// waits for a request with `awaitRequest`, which the arrival itself resumes. A call from a crash-world incarnation
/// that is dead (`CrashPoints.scope?.life`, docs/TESTING.md 2, "Crash injection") is dropped: it is neither logged
/// nor served, and an answer that comes after its caller died is never delivered. Answers are shaped as `shape` says
/// (scripted `unsigned.age`, omitted fields, lazy members), so a test of a server quirk runs here.
///
/// Components that take a `RequestSender` use `sender(time:)` with their own source, which stamps their receipts;
/// runtime and app compositions reach the server through FabricNet's real request code over `MemoryTransport`
/// (FabricTestDoubles). Requests from both are the same `ServerRequest`s.
///
/// ```swift
/// let time = ManualTimeSource()     // the server clock
/// let client = ManualTimeSource()   // the component's clock
/// let server = MemoryHomeserver(time: time)
/// let sender = server.sender(time: client.timeSource)
/// let sync = Sync(since: token, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0))
/// let poll = client.activity.root("client") { try? await sender.send(sync, scope: scope, options: options) }
/// _ = await server.awaitRequest(.sync)
/// await time.settle()
/// await time.advance(by: .seconds(30))   // the poll is answered empty
/// ```
package final class MemoryHomeserver: Sendable {
    /// The server clock: long-poll deadlines sleep on its continuous clock and its activity counts their timers.
    package let time: ManualTimeSource
    /// The server's wall-clock time when `time` read zero: `Date` headers and `unsigned.age` count from it.
    package let epoch: ServerInstant
    /// Scripts, routes, parked requests and the log.
    private let state = Mutex(HomeserverState())
    /// Who is told of each stimulus before it acts (`observeStimuli`); none until a rig asks.
    private let stimulusObserver = Mutex<StimulusObserver?>(nil)
    /// The request bodies that reach the server only as the test moves them (`flowBodies(of:)`).
    let bodyFlows = RequestBodyFlows()

    /// Monday 2026-10-26 09:00 UTC, where the design corpus's history starts (DESIGN 5.2).
    package static let defaultEpoch = ServerInstant(milliseconds: 1_793_005_200_000)

    /// A server on `time` whose wall clock reads `epoch` at the clock's start.
    package init(time: ManualTimeSource, epoch: ServerInstant = MemoryHomeserver.defaultEpoch) {
        self.time = time
        self.epoch = epoch
    }

    /// The server's wall clock now: the epoch moved by the server clock.
    package var now: ServerInstant {
        epoch.advanced(by: time.continuous.now.offset)
    }

    // MARK: Scripts

    /// Answers the next request `match` names with `outcome`, once, ahead of routes and standing answers; outcomes
    /// queued for one match answer in queue order.
    package func enqueue(_ outcome: ServerOutcome, for match: RequestPattern) {
        state.withLock { $0.queued.append(ScriptedAnswer(match: match, outcome: outcome)) }
    }

    /// Answers every request `match` names with `outcome`: the parked ones now, oldest first, and every later one on
    /// arrival, until `stopAnswering(match)`. A later standing answer for the same match replaces this one.
    package func answerAlways(_ match: RequestPattern, with outcome: ServerOutcome) {
        noteStimulus()
        let effects = state.withLock { state -> ArrivalEffects in
            state.standing.removeAll { $0.match == match }
            state.standing.append(ScriptedAnswer(match: match, outcome: outcome))
            var effects = ArrivalEffects()
            for parked in state.parked where !parked.held && match.matches(parked.request) {
                effects.merge(state.finish(parked.ticket, with: outcome, by: .standing, server: self))
            }
            return effects
        }
        effects.perform()
    }

    /// Ends the standing answer of `match`.
    package func stopAnswering(_ match: RequestPattern) {
        state.withLock { $0.standing.removeAll { $0.match == match } }
    }

    /// Holds back every request `match` names that arrives from now on, ahead of queued answers, standing answers and
    /// routes, as a server or a proxy that has not answered yet would: it parks (no long-poll timer runs for it) and
    /// stays parked whatever the routes write, until `release(_:)` lets it go on or its caller withdraws it. A fault
    /// the test injects, not a rule of a homeserver's, so no interop check covers it. The request log records it
    /// `parked` and `awaitRequest` counts it on arrival, so a test waits for the held request as an event. With
    /// `predicate`, only the requests of `match` it accepts are held (a `/sync` without `since`, a bootstrap chunk).
    package func hold(_ match: RequestPattern, where predicate: @escaping @Sendable (ServerRequest) -> Bool = { _ in true }) {
        state.withLock { $0.holds.append(HoldRule(match: match, predicate: predicate)) }
    }

    /// Ends `hold(match)` and lets every request it holds go on, oldest first, as if it arrived now: a queued answer, a
    /// standing answer, the routes, the long-poll rule, else it stays parked. A request another hold still names stays
    /// held. Returns how many it let go; one its caller withdrew meanwhile is gone and not counted.
    @discardableResult
    package func release(_ match: RequestPattern) -> Int {
        noteStimulus()
        var released = 0
        let effects = state.withLock { state in
            state.release(match, now: time.continuous.now, server: self, released: &released)
        }
        effects.perform()
        return released
    }

    /// Answers the oldest parked request `match` names with `response` (a held one excepted: only `release` lets it go
    /// on) and returns its exchange as answered; absent when none is parked.
    @discardableResult
    package func answer(_ match: RequestPattern, with response: ServerResponse) -> ServerExchange? {
        noteStimulus()
        return answerOldest(match, with: .response(response))
    }

    /// Fails the oldest parked request `match` names with `fault` (a held one excepted) and returns its exchange as
    /// failed; absent when none is parked.
    @discardableResult
    package func fail(_ match: RequestPattern, with fault: ServerFault) -> ServerExchange? {
        noteStimulus()
        return answerOldest(match, with: .fault(fault))
    }

    /// Adds a stateful route after the existing ones; routes are asked in the order they were added.
    package func addRoute(_ route: MemoryRoute) {
        state.withLock { $0.routes.append(route) }
    }

    /// Shapes every later answer to the requests `match` names; rules apply in the order they were added.
    package func shape(_ match: RequestPattern, _ shaping: ResponseShaping) {
        state.withLock { $0.shapings.append(ShapingRule(match: match, shaping: shaping)) }
    }

    /// Ends every shaping rule added for `match`: answers given from now on, the parked requests' included, are no
    /// longer shaped by them (a fault the test lifts, such as a room made defective in the sync).
    package func stopShaping(_ match: RequestPattern) {
        state.withLock { $0.shapings.removeAll { $0.match == match } }
    }

    /// Paces the answers to the next `times` requests `match` names (`BodyPacing`): their caller gets the head after
    /// `pacing.firstByte` of the server clock and then the body a chunk per second, and the answer completes once the
    /// body is whole. Only a caller that takes progress (`MemoryTransport`, through `receive(_:ticket:progress:reply:)`)
    /// is paced; any other gets the answer whole. `pacedBodies` records how each paced body flowed.
    package func pace(_ match: RequestPattern, _ pacing: BodyPacing, times: Int = 1) {
        state.withLock { $0.pacings.append(PacingRule(match: match, pacing: pacing, remaining: max(times, 0))) }
    }

    /// Every paced answer so far, in the order its body began to flow, and how it flowed.
    package var pacedBodies: [PacedBody] {
        state.withLock { $0.paced.map(\.body) }
    }

    /// Sets what happens to a `/sync` with `since` that nothing scripted answers.
    package func setLongPolls(_ mode: LongPollMode) {
        state.withLock { $0.longPolls = mode }
    }

    /// Runs `body` on a context over the parked requests, inside the server's critical section, and delivers the
    /// answers it gave: a stimulus from outside the request flow (a peer's message reaching the parked `/sync` of the
    /// accounts in its room) that is atomic with respect to arrivals.
    package func update(_ body: (inout RouteContext) -> Void) {
        noteStimulus()
        let effects = state.withLock { state -> ArrivalEffects in
            var context = RouteContext(now: now, parked: state.parkedRequests)
            body(&context)
            return state.apply(context, by: .stimulus, server: self)
        }
        effects.perform()
    }

    /// Stops the server: every parked request fails with `connectionLost`, their long-poll timers end, every
    /// `awaitRequest` ends with `.shutDown`, and later requests fail with `notConnected` and are not logged. A test
    /// that leaves requests parked calls it last, so no task stays parked on the server.
    package func shutDown() {
        noteStimulus()
        bodyFlows.failAll(.connectionLost)
        let effects = state.withLock { state -> ArrivalEffects in
            state.phase = .shutDown
            var effects = ArrivalEffects()
            for case .flowing(let task, _) in state.pacers.values {
                effects.timers.append(LongPollTimer(cancel: { task.cancel() }))
            }
            for parked in state.parked {
                effects.merge(state.finish(parked.ticket, with: .fault(.connectionLost), by: .shutDown, server: self))
            }
            effects.waiters += state.waiters.values.map { WaiterResumption(resumer: $0.resumer, wait: .shutDown) }
            state.waiters = [:]
            return effects
        }
        effects.perform()
    }

    /// Tells `observer` of every stimulus the test gives the server from outside a member's wire, each time before it
    /// acts: `answer`, `fail`, `answerAlways`, `update`, `shutDown`, and every request of an in-process peer or a
    /// `RequestSender` (`exchange`). A request through `receive` (`MemoryTransport`, a member's own wire) is not one, and
    /// neither is what the server does on its own (a route's answer, a long poll's timeout). A `HostRig`'s self-check
    /// observes them, so work after its settle and before one of them is found at it (docs/TESTING.md 2 "Processes").
    /// A later observer replaces this one; `observer` is never called inside the server's critical section.
    package func observeStimuli(_ observer: @escaping @Sendable () -> Void) {
        stimulusObserver.withLock { $0 = StimulusObserver(notify: observer) }
    }

    // MARK: Forks

    /// A server on `time` with this one's scripts and rules as they stand now, and nothing else: a suite builds one world
    /// per test process and each test forks it (DESIGN.md 5.2, `DesignCorpusTemplate`). The fork copies the queued and
    /// standing answers, the shaping rules, the pacing rules with the answers each has left to pace, the holds and the
    /// long-poll mode, and its wall clock reads this server's `now` at the fork's start: its epoch is this server's `now`
    /// less `time`'s reading, so timestamps never run back. It starts serving, with an empty request log and nothing
    /// parked, held, paced or awaited (those are this server's callers'), and with no stimulus observer.
    ///
    /// Routes are not copied: each route's closure holds the state of the owner that added it, and a copy would share
    /// that state with this server. Each owner forks itself onto the fork instead (`ServerModel.fork(onto:)`), in the
    /// order the routes should be asked. Nothing done to one server afterwards shows in the other.
    package func fork(time: ManualTimeSource) -> MemoryHomeserver {
        let rules = state.withLock { $0.rules }
        let fork = MemoryHomeserver(time: time, epoch: now.advanced(by: .zero - time.continuous.now.offset))
        fork.state.withLock { $0.adopt(rules) }
        return fork
    }

    // MARK: Request log

    /// Every request received, in arrival order, with what became of it.
    package var exchanges: [ServerExchange] {
        state.withLock { $0.exchanges }
    }

    /// The exchanges of the requests `match` names, in arrival order.
    package func exchanges(matching match: RequestPattern) -> [ServerExchange] {
        exchanges.filter { match.matches($0.request) }
    }

    /// How many requests `match` names were received.
    package func count(matching match: RequestPattern) -> Int {
        state.withLock { state in state.log.filter { match.matches($0.request) }.count }
    }

    /// The requests parked now, oldest first.
    package var parked: [ServerExchange] {
        state.withLock { state in state.parked.map { state.exchange(at: $0.exchange) } }
    }

    /// The most requests `match` names that were in flight at once, from arrival to answer; a request answered on
    /// arrival counts as in flight for that instant.
    package func peakInFlight(matching match: RequestPattern) -> Int {
        state.withLock { $0.peakInFlight(matching: match) }
    }

    /// How many calls came from a dead crash-world incarnation and were dropped unlogged.
    package var droppedCalls: Int {
        state.withLock { $0.droppedCalls }
    }

    /// Returns once the `count`-th request `match` names has arrived (at once when it already has; a count below 1 is
    /// 1), with its exchange as it stood after the arrival was handled; or when the calling task is cancelled or the
    /// server shuts down first. The arrival resumes the wait, so a test never polls the log.
    package func awaitRequest(_ match: RequestPattern, count: Int = 1) async -> RequestWait {
        let ticket = state.withLock { $0.issueWaiterTicket() }
        let target = max(count, 1)
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<RequestWait, Never>) in
                let now = state.withLock { state -> RequestWait? in
                    let seen = state.log.indices.filter { match.matches(state.log[$0].request) }
                    if seen.count >= target {
                        return .arrived(state.exchange(at: ServerExchangeID(position: seen[target - 1])))
                    }
                    if case .shutDown = state.phase {
                        return .shutDown
                    }
                    if Task.isCancelled {
                        return .cancelled
                    }
                    state.waiters[ticket] = RequestWaiter(
                        match: match, remaining: target - seen.count, resumer: resumer)
                    return nil
                }
                if let now {
                    resumer.resume(returning: now)
                }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: ticket) }
            waiter?.resumer.resume(returning: .cancelled)
        }
    }

    /// `awaitRequest` for the first request with `method` and exactly `path`.
    package func awaitRequest(method: HTTPMethod, path: String) async -> RequestWait {
        await awaitRequest(RequestPattern(method, path))
    }

    // MARK: Exchanges

    /// Sends `request` to the server and waits, as a tracked wait, for what comes back: a `RequestSender` call, or an
    /// in-process peer talking to the server. Cancelling the calling task withdraws a parked request.
    package func exchange(_ request: ServerRequest) async -> ServerReply {
        noteStimulus()
        let ticket = issueTicket()
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<ServerReply, Never>) in
                receive(request, ticket: ticket) { reply in resumer.resume(returning: reply) }
            }
        } onCancel: {
            withdraw(ticket)
        }
    }

    /// A ticket for a request about to be received, so the caller can withdraw it even before it is parked.
    package func issueTicket() -> ServerTicket {
        state.withLock { $0.issueTicket() }
    }

    /// Receives `request` under `ticket` and hands what comes back to `reply`, once: at once for a request answered on
    /// arrival or refused, later for a parked one. `reply` is never called inside the server's critical section. A
    /// request from a dead incarnation, or from a task already cancelled, is refused and not logged; after `shutDown`
    /// a request fails with `notConnected`, unlogged. Synchronous, so the HTTP transport adapter can call it from
    /// `start`.
    package func receive(
        _ request: ServerRequest, ticket: ServerTicket, reply: @escaping @Sendable (ServerReply) -> Void
    ) {
        receive(request, ticket: ticket, progress: nil, reply: reply)
    }

    /// `receive(_:ticket:reply:)` for a caller that takes the parts of a paced answer before the answer itself
    /// (`pace(_:_:times:)`): `progress` gets the head and each chunk of the body, outside the server's critical
    /// section, then `reply` the answer once its body is whole.
    package func receive(
        _ request: ServerRequest, ticket: ServerTicket, progress: (@Sendable (ServerProgress) -> Void)?,
        reply: @escaping @Sendable (ServerReply) -> Void
    ) {
        let caller = CrashPoints.scope
        let effects = state.withLock { state -> ArrivalEffects in
            if let caller, caller.life != .alive {
                state.droppedCalls += 1
                return ArrivalEffects(delivery: Delivery(reply: reply, value: .refused(.callerDead)))
            }
            if Task.isCancelled {
                return ArrivalEffects(delivery: Delivery(reply: reply, value: .refused(.cancelled)))
            }
            if case .shutDown = state.phase {
                return ArrivalEffects(delivery: Delivery(reply: reply, value: .failed(.notConnected)))
            }
            return state.arrive(
                Arrival(request: request, ticket: ticket, caller: caller, progress: progress, reply: reply), now: time.continuous.now,
                server: self)
        }
        effects.perform()
    }

    /// Withdraws the request of `ticket` if it is parked: its caller gave up (a cancelled task, a cancelled transport
    /// handle), or cuts its body if that still flows (`flowBodies(of:)`), so the server never receives it. The caller's
    /// `reply` gets `.refused(.cancelled)`.
    package func withdraw(_ ticket: ServerTicket) {
        guard !bodyFlows.cut(ticket) else {
            return
        }
        let effects = state.withLock { $0.withdraw(ticket) }
        effects.perform()
    }

    /// Records the end of every parked request of the crash world `scope`, as a server sees the connections of a process
    /// that died close: each leaves the in-flight count at once (`peakInFlight(matching:)`) and the request log records
    /// it `callerDied`. Nothing is delivered and the entry stays parked, so the dead caller's task stays where it was,
    /// parked at an outside wait, as a dead process's thread would (an answer or a refusal would wake it to run on in its
    /// dead world); whatever ends the entry later (an answer, which goes undelivered, a withdrawal, the shutdown) leaves
    /// the log as it is. A `HostRig` calls it at the instant a member dies (`RigHost.sever()`), so a dead member never
    /// holds a request open beside its successor's, as no killed process does (BB-A6).
    package func closeConnections(of scope: CrashScope) {
        state.withLock { $0.closeConnections(of: scope) }
    }

    // MARK: Internal

    /// Tells the stimulus observer, if any, that a stimulus is about to act.
    private func noteStimulus() {
        stimulusObserver.withLock { $0 }?.notify()
    }

    /// Answers the oldest parked request `match` names.
    private func answerOldest(_ match: RequestPattern, with outcome: ServerOutcome) -> ServerExchange? {
        let answered = state.withLock { state -> AnsweredOldest? in
            guard let oldest = state.parked.first(where: { !$0.held && match.matches($0.request) }) else {
                return nil
            }
            let effects = state.finish(oldest.ticket, with: outcome, by: .test, server: self)
            return AnsweredOldest(effects: effects, exchange: state.exchange(at: oldest.exchange))
        }
        answered?.effects.perform()
        return answered?.exchange
    }

    /// Answers the long poll of `ticket` empty when its timer fires and it is still parked.
    fileprivate func expireLongPoll(_ ticket: ServerTicket) {
        let effects = state.withLock { state -> ArrivalEffects in
            guard let parked = state.parked.first(where: { $0.ticket == ticket }),
                let since = parked.request.queryValue("since")
            else {
                return ArrivalEffects()
            }
            return state.finish(ticket, with: LongPolls.empty(since: since), by: .longPollTimeout, server: self)
        }
        effects.perform()
    }

    /// The answer `response` to `request` as it leaves the server: shaped by the rules that match, with its headers.
    fileprivate func deliver(_ response: ServerResponse, to request: ServerRequest, rules: [ShapingRule])
        -> DeliveredAnswer
    {
        let serverNow = now
        let applying = rules.filter { $0.match.matches(request) }.map(\.shaping)
        let body: [UInt8]
        let contentType: String
        switch response.body {
        case .json(let json):
            body = applying.reduce(json) { Shaper.apply($1, to: $0, now: serverNow) }.encoded()
            contentType = "application/json"
        case .bytes(let bytes, let type):
            body = bytes
            contentType = type
        }
        let dated = !applying.contains(.withoutDate)
        let date = applying.reduce(serverNow) { date, shaping in
            if case .shiftingDate(let shift) = shaping { date.advanced(by: shift) } else { date }
        }
        var fields = [ResponseHeaders.Field(name: "Content-Type", value: contentType)]
        var serverDate: Knowledge<ServerInstant> = dated ? .known(date) : .unknown(.notReportedByServer)
        if dated {
            var text = HTTPDateText.format(date)
            for case .manglingDate(let mangling) in applying {
                switch mangling {
                case .doubled(let offset):
                    text = HTTPDateText.format(date.advanced(by: offset)) + ", " + text
                    serverDate = .known(max(date, date.advanced(by: offset)))
                case .replaced(let replacement):
                    text = replacement
                    serverDate = .unknown(.notReportedByServer)
                }
            }
            fields.append(ResponseHeaders.Field(name: "Date", value: text))
        }
        return DeliveredAnswer(
            status: response.status, headers: ResponseHeaders(fields: fields + response.headers), body: body,
            serverDate: serverDate)
    }

    /// Hands `value`, the reply to the paced request of `ticket` (exchange `exchange`), to `reply`: a failure or
    /// refusal at once; an answer by flowing its body on the server clock as `pacing` says, in a task of the server's
    /// activity that `withdraw` cancels, which cuts it. Called outside the critical section.
    fileprivate func flow(
        _ value: ServerReply, ticket: ServerTicket, exchange: ServerExchangeID, pacing: BodyPacing,
        progress: @escaping @Sendable (ServerProgress) -> Void, reply: @escaping @Sendable (ServerReply) -> Void
    ) {
        guard case .answered(let answer) = value else {
            state.withLock { _ = $0.pacers.removeValue(forKey: ticket) }
            reply(value)
            return
        }
        let size = answer.body.count
        let record = state.withLock { state -> Int? in
            let withdrawn: Bool
            if case .withdrawnBeforeFlow? = state.pacers[ticket] {
                withdrawn = true
            } else {
                withdrawn = false
            }
            let began = time.continuous.now.offset
            state.paced.append(PacedRecord(exchange: exchange, size: size, flow: withdrawn ? .cut : .flowing, began: began, ended: withdrawn ? began : nil))
            if withdrawn {
                state.pacers[ticket] = nil
                return nil
            }
            return state.paced.count - 1
        }
        guard let record else {
            reply(.refused(.cancelled))
            return
        }
        let clock = time.continuous
        let start = clock.now
        let task = time.activity.root("memoryHomeserver.pacedBody") {
            do {
                try await clock.sleep(until: start.advanced(by: pacing.firstByte), tolerance: nil)
                progress(.head)
                var sent = 0
                var second: Int64 = 1
                while sent < size {
                    try await clock.sleep(until: start.advanced(by: pacing.firstByte + .seconds(second)), tolerance: nil)
                    let chunk = min(pacing.bytesPerSecond, size - sent)
                    sent += chunk
                    self.state.withLock { $0.paced[record].delivered = sent }
                    progress(.bytes(chunk))
                    second += 1
                }
            } catch {
                let ended = clock.now.offset
                self.state.withLock { state in
                    state.paced[record].flow = .cut
                    state.paced[record].ended = ended
                    state.pacers[ticket] = nil
                }
                reply(.refused(.cancelled))
                return
            }
            let ended = clock.now.offset
            self.state.withLock { state in
                state.paced[record].flow = .completed
                state.paced[record].ended = ended
                state.pacers[ticket] = nil
            }
            reply(.answered(answer))
        }
        let cutAlready = state.withLock { state -> Bool in
            guard case .awaitingAnswer? = state.pacers[ticket] else {
                return true
            }
            state.pacers[ticket] = .flowing(task, record: record)
            return false
        }
        if cutAlready {
            task.cancel()
        }
    }

    /// Starts the timer that answers the long poll of `ticket` empty once the server clock reaches `deadline`.
    fileprivate func startLongPollTimer(_ ticket: ServerTicket, deadline: ManualClock.Instant) -> LongPollTimer {
        let clock = time.continuous
        let task = time.activity.root("memoryHomeserver.longPoll") {
            do {
                try await clock.sleep(until: deadline, tolerance: nil)
            } catch {
                return
            }
            self.expireLongPoll(ticket)
        }
        return LongPollTimer(cancel: { task.cancel() })
    }
}

/// Who `MemoryHomeserver.observeStimuli(_:)` tells of a stimulus.
private struct StimulusObserver: Sendable {
    /// Called before the stimulus acts.
    let notify: @Sendable () -> Void
}

/// A request's handle in the server, issued before it is received so its caller can withdraw it at any time.
package struct ServerTicket: Sendable, Hashable {
    /// The ticket's number.
    let number: Int
}

/// What the server does with a `/sync` that has `since` and that no script or route answers.
package enum LongPollMode: Sendable, Hashable {
    /// Parks it and answers it empty (`next_batch` = `since`) when the server clock passes its `timeout`, at once
    /// for a timeout of 0: a real server's long poll.
    case answerEmptyAtTimeout
    /// Parks it until the test, a route or a stimulus answers it, whatever its timeout.
    case parkUntilAnswered
}

/// The long-poll rule.
enum LongPolls {
    /// The deadline of `request`'s empty answer, when the rule applies to it: a `/sync` with `since`, under
    /// `answerEmptyAtTimeout`. Its `timeout` is whole milliseconds; a missing or unreadable one is 0, the spec's default.
    static func deadline(of request: ServerRequest, mode: LongPollMode, arrivedAt: ManualClock.Instant)
        -> LongPollDeadline
    {
        guard case .answerEmptyAtTimeout = mode, RequestPattern.sync.matches(request),
            let since = request.queryValue("since")
        else {
            return .notALongPoll
        }
        let milliseconds = request.queryValue("timeout").flatMap { Int64($0) } ?? 0
        guard milliseconds > 0 else {
            return .now(since: since)
        }
        return .at(arrivedAt.advanced(by: .milliseconds(milliseconds)))
    }

    /// The empty answer to a long poll from `since`: `next_batch` stays at `since`.
    static func empty(since: String) -> ServerOutcome {
        .response(.ok(["next_batch": .string(since)]))
    }
}

/// When a request's empty long-poll answer is due.
enum LongPollDeadline {
    /// The rule does not apply: not a `/sync` with `since`, or long polls park until answered.
    case notALongPoll
    /// Now, with the request's `since`: the timeout is 0.
    case now(since: String)
    /// When the server clock reaches this instant.
    case at(ManualClock.Instant)
}

/// Cancels a long poll's timer task.
struct LongPollTimer: Sendable {
    /// Cancels the task.
    let cancel: @Sendable () -> Void
}

/// Whether the server serves requests.
private enum ServerPhase {
    /// It serves them.
    case running
    /// `shutDown()` stopped it.
    case shutDown
}

/// The effects and the exchange of `answerOldest`.
private struct AnsweredOldest {
    /// What remains to do outside the critical section.
    let effects: ArrivalEffects
    /// The exchange as answered.
    let exchange: ServerExchange
}

/// A queued or standing scripted answer.
private struct ScriptedAnswer: Sendable {
    /// The requests it answers.
    let match: RequestPattern
    /// The answer.
    let outcome: ServerOutcome
}

/// A shaping rule.
struct ShapingRule: Sendable {
    /// The requests whose answers it shapes.
    let match: RequestPattern
    /// The rewrite.
    let shaping: ResponseShaping
}

/// A request arriving, before the server decided what to do with it.
private struct Arrival {
    /// The request.
    let request: ServerRequest
    /// Its ticket.
    let ticket: ServerTicket
    /// The caller's crash scope, when it runs in one.
    let caller: CrashScope?
    /// Where the parts of a paced answer go; absent for a caller that takes answers whole.
    let progress: (@Sendable (ServerProgress) -> Void)?
    /// Where its reply goes.
    let reply: @Sendable (ServerReply) -> Void
}

/// A parked request.
private struct ParkedEntry {
    /// Its ticket.
    let ticket: ServerTicket
    /// Its exchange in the log.
    let exchange: ServerExchangeID
    /// The request.
    let request: ServerRequest
    /// The caller's crash scope, when it runs in one: an answer after its death is not delivered.
    let caller: CrashScope?
    /// Where its reply goes.
    let reply: @Sendable (ServerReply) -> Void
    /// The timer of a long poll.
    var timer: LongPollTimer?
    /// Whether its caller's crash world died while it was parked (`closeConnections(of:)`): the log already records
    /// its end, so whatever later ends the entry (an answer, a withdrawal, the shutdown) leaves the log as it is.
    var connectionClosed = false
    /// Whether a `hold` parked it, so that only its `release` lets it go on.
    var held = false
}

/// One `hold`: the requests of `match` that `predicate` accepts.
private struct HoldRule {
    /// The requests it may hold.
    let match: RequestPattern
    /// Which of them it holds.
    let predicate: @Sendable (ServerRequest) -> Bool

    /// Whether it holds `request`.
    func holds(_ request: ServerRequest) -> Bool {
        match.matches(request) && predicate(request)
    }
}

/// One logged request.
private struct ExchangeRecord {
    /// The request.
    let request: ServerRequest
    /// The server clock at arrival.
    let arrivedAt: ManualClock.Instant
    /// Where it stands.
    var disposition: ExchangeDisposition
    /// The log event at which it arrived.
    let opened: Int
    /// The log event at which it ended; absent while parked.
    var closed: Int?
}

/// A task waiting in `awaitRequest`.
private struct RequestWaiter {
    /// The requests it counts.
    let match: RequestPattern
    /// How many more must arrive.
    var remaining: Int
    /// Ends its wait.
    let resumer: TrackedResumer<RequestWait, Never>
}

/// A reply to hand over once the critical section ends.
private struct Delivery {
    /// Where it goes.
    let reply: @Sendable (ServerReply) -> Void
    /// What it is.
    let value: ServerReply
}

/// An `awaitRequest` to resume once the critical section ends.
private struct WaiterResumption {
    /// Its resumer.
    let resumer: TrackedResumer<RequestWait, Never>
    /// How it ends.
    let wait: RequestWait
}

/// What a critical section of the server leaves to do outside it, in this order: timers to cancel, replies to deliver,
/// waits to resume.
private struct ArrivalEffects {
    /// Timers of long polls that ended.
    var timers: [LongPollTimer] = []
    /// Replies.
    var deliveries: [Delivery] = []
    /// Request waits.
    var waiters: [WaiterResumption] = []

    /// Nothing to do.
    init() {}

    /// One delivery.
    init(delivery: Delivery) {
        deliveries = [delivery]
    }

    /// Adds `other`'s work after this one's.
    mutating func merge(_ other: ArrivalEffects) {
        timers += other.timers
        deliveries += other.deliveries
        waiters += other.waiters
    }

    /// Does it all.
    func perform() {
        timers.forEach { $0.cancel() }
        deliveries.forEach { $0.reply($0.value) }
        waiters.forEach { $0.resumer.resume(returning: $0.wait) }
    }
}

/// The scripts and rules a fork copies (`MemoryHomeserver.fork(time:)`): values all, so a copy shares nothing.
private struct ServerRules {
    /// Queued answers, in queue order.
    let queued: [ScriptedAnswer]
    /// Standing answers, in the order they were added.
    let standing: [ScriptedAnswer]
    /// Shaping rules, in the order they were added.
    let shapings: [ShapingRule]
    /// Pacing rules, with the answers each has left to pace.
    let pacings: [PacingRule]
    /// What happens to an unanswered long poll.
    let longPolls: LongPollMode
    /// Holds, in the order they were added.
    let holds: [HoldRule]
}

/// The server's mutable state.
private struct HomeserverState {
    /// Serving or shut down.
    var phase = ServerPhase.running
    /// Every request received, in arrival order.
    var log: [ExchangeRecord] = []
    /// Parked requests, oldest first.
    var parked: [ParkedEntry] = []
    /// Outcomes for the next matching requests, in queue order.
    var queued: [ScriptedAnswer] = []
    /// Standing answers, in the order they were added.
    var standing: [ScriptedAnswer] = []
    /// Stateful routes, in the order they were added.
    var routes: [MemoryRoute] = []
    /// Shaping rules, in the order they were added.
    var shapings: [ShapingRule] = []
    /// Pacing rules, in the order they were added.
    var pacings: [PacingRule] = []
    /// The pacing of each paced request still under way, by ticket.
    var pacers: [ServerTicket: PacerState] = [:]
    /// Every paced body, in the order it began to flow.
    var paced: [PacedRecord] = []
    /// What happens to an unanswered long poll.
    var longPolls = LongPollMode.answerEmptyAtTimeout
    /// The requests `hold` holds back, in the order they were added.
    var holds: [HoldRule] = []
    /// `awaitRequest` waiters by ticket.
    var waiters: [Int: RequestWaiter] = [:]
    /// Calls dropped because their incarnation was dead.
    var droppedCalls = 0
    /// The last request ticket handed out.
    private var lastTicket = 0
    /// The last waiter ticket handed out.
    private var lastWaiterTicket = 0
    /// Log events so far: arrivals and ends, numbered in order.
    private var events = 0

    /// The scripts and rules as they stand.
    var rules: ServerRules {
        ServerRules(queued: queued, standing: standing, shapings: shapings, pacings: pacings, longPolls: longPolls, holds: holds)
    }

    /// Takes `rules` as this state's scripts and rules.
    mutating func adopt(_ rules: ServerRules) {
        queued = rules.queued
        standing = rules.standing
        shapings = rules.shapings
        pacings = rules.pacings
        longPolls = rules.longPolls
        holds = rules.holds
    }

    /// Every exchange of the log as it stands.
    var exchanges: [ServerExchange] {
        log.indices.map { exchange(at: ServerExchangeID(position: $0)) }
    }

    /// The parked requests as routes see them: a held one is not theirs to answer (`hold`), so they do not see it.
    var parkedRequests: [ParkedRequest] {
        parked.filter { !$0.held }.map { ParkedRequest(exchange: $0.exchange, request: $0.request) }
    }

    /// The exchange `id` as it stands.
    func exchange(at id: ServerExchangeID) -> ServerExchange {
        let record = log[id.position]
        return ServerExchange(
            id: id, request: record.request, arrivedAt: record.arrivedAt, disposition: record.disposition)
    }

    /// A new request ticket.
    mutating func issueTicket() -> ServerTicket {
        lastTicket += 1
        return ServerTicket(number: lastTicket)
    }

    /// A new waiter ticket.
    mutating func issueWaiterTicket() -> Int {
        lastWaiterTicket += 1
        return lastWaiterTicket
    }

    /// Logs `arrival` and answers or parks it: a queued answer, a standing answer, the routes in order, the long-poll
    /// rule, else it parks. Then counts it for the waiters.
    mutating func arrive(_ arrival: Arrival, now: ManualClock.Instant, server: MemoryHomeserver) -> ArrivalEffects {
        let id = ServerExchangeID(position: log.count)
        events += 1
        log.append(
            ExchangeRecord(request: arrival.request, arrivedAt: now, disposition: .parked, opened: events, closed: nil))
        var reply = arrival.reply
        if let progress = arrival.progress, let index = pacings.firstIndex(where: { $0.remaining > 0 && $0.match.matches(arrival.request) }) {
            pacings[index].remaining -= 1
            let pacing = pacings[index].pacing
            let ticket = arrival.ticket
            let original = arrival.reply
            pacers[ticket] = .awaitingAnswer
            reply = { [weak server] value in
                guard let server else {
                    original(value)
                    return
                }
                server.flow(value, ticket: ticket, exchange: id, pacing: pacing, progress: progress, reply: original)
            }
        }
        let entry = { (timer: LongPollTimer?) in
            ParkedEntry(
                ticket: arrival.ticket, exchange: id, request: arrival.request, caller: arrival.caller,
                reply: reply, timer: timer)
        }
        var effects = ArrivalEffects()
        if holds.contains(where: { $0.holds(arrival.request) }) {
            var held = entry(nil)
            held.held = true
            parked.append(held)
            effects.waiters += countForWaiters(id)
            return effects
        }
        switch decide(arrival.request, server: server, effects: &effects) {
        case .answer(let outcome, let source):
            parked.append(entry(nil))
            effects.merge(finish(arrival.ticket, with: outcome, by: source, server: server))
        case .park:
            switch LongPolls.deadline(of: arrival.request, mode: longPolls, arrivedAt: now) {
            case .notALongPoll:
                parked.append(entry(nil))
            case .now(let since):
                parked.append(entry(nil))
                effects.merge(
                    finish(arrival.ticket, with: LongPolls.empty(since: since), by: .longPollTimeout, server: server))
            case .at(let deadline):
                parked.append(entry(server.startLongPollTimer(arrival.ticket, deadline: deadline)))
            }
        case .parkForRoute:
            parked.append(entry(nil))
        }
        effects.waiters += countForWaiters(id)
        return effects
    }

    /// What answers a new request, and the answers routes gave to parked ones on the way.
    private mutating func decide(_ request: ServerRequest, server: MemoryHomeserver, effects: inout ArrivalEffects)
        -> Decision
    {
        if let index = queued.firstIndex(where: { $0.match.matches(request) }) {
            return .answer(queued.remove(at: index).outcome, .queued)
        }
        if let standing = standing.last(where: { $0.match.matches(request) }) {
            return .answer(standing.outcome, .standing)
        }
        for route in routes where route.match.matches(request) {
            var context = RouteContext(now: server.now, parked: parkedRequests)
            let reply = route.respond(request, &context)
            effects.merge(apply(context, by: .route(route.name), server: server))
            switch reply {
            case .answer(let outcome): return .answer(outcome, .route(route.name))
            case .park: return .parkForRoute
            case .pass: continue
            }
        }
        return .park
    }

    /// Ends the hold of `match` and lets each request it held go on, oldest first, as `arrive` would at `now` (a request
    /// another hold names stays held); adds one to `released` for each.
    mutating func release(_ match: RequestPattern, now: ManualClock.Instant, server: MemoryHomeserver, released: inout Int) -> ArrivalEffects {
        holds.removeAll { $0.match == match }
        var effects = ArrivalEffects()
        let tickets = parked.filter { entry in
            entry.held && match.matches(entry.request) && !holds.contains { $0.holds(entry.request) }
        }.map(\.ticket)
        for ticket in tickets {
            guard let index = parked.firstIndex(where: { $0.ticket == ticket }) else {
                continue
            }
            parked[index].held = false
            released += 1
            let request = parked[index].request
            switch decide(request, server: server, effects: &effects) {
            case .answer(let outcome, let source):
                effects.merge(finish(ticket, with: outcome, by: source, server: server))
            case .park:
                switch LongPolls.deadline(of: request, mode: longPolls, arrivedAt: now) {
                case .notALongPoll:
                    break
                case .now(let since):
                    effects.merge(finish(ticket, with: LongPolls.empty(since: since), by: .longPollTimeout, server: server))
                case .at(let deadline):
                    if let current = parked.firstIndex(where: { $0.ticket == ticket }) {
                        parked[current].timer = server.startLongPollTimer(ticket, deadline: deadline)
                    }
                }
            case .parkForRoute:
                break
            }
        }
        return effects
    }

    /// Delivers the answers `context` gave to parked requests.
    mutating func apply(_ context: RouteContext, by source: AnswerSource, server: MemoryHomeserver) -> ArrivalEffects {
        var effects = ArrivalEffects()
        for answer in context.answers {
            guard let entry = parked.first(where: { $0.exchange == answer.exchange }) else {
                continue
            }
            effects.merge(finish(entry.ticket, with: answer.outcome, by: source, server: server))
        }
        return effects
    }

    /// Ends the parked request of `ticket` with `outcome`: logs how it ended and delivers it, unless its caller died,
    /// in which case nothing is delivered.
    mutating func finish(_ ticket: ServerTicket, with outcome: ServerOutcome, by source: AnswerSource, server: MemoryHomeserver)
        -> ArrivalEffects
    {
        guard let index = parked.firstIndex(where: { $0.ticket == ticket }) else {
            return ArrivalEffects()
        }
        let entry = parked.remove(at: index)
        var effects = ArrivalEffects()
        effects.timers = entry.timer.map { [$0] } ?? []
        let value: ServerReply
        let disposition: ExchangeDisposition
        if let caller = entry.caller, caller.life != .alive {
            value = .refused(.callerDead)
            disposition = .undeliverable
        } else {
            switch outcome {
            case .response(let response):
                value = .answered(server.deliver(response, to: entry.request, rules: shapings))
                disposition = .answered(status: response.status, by: source)
            case .fault(let fault):
                value = .failed(fault)
                disposition = .failed(fault, by: source)
            }
        }
        if !entry.connectionClosed {
            close(entry.exchange, as: disposition)
        }
        effects.deliveries = [Delivery(reply: entry.reply, value: value)]
        return effects
    }

    /// Withdraws the parked request of `ticket`.
    mutating func withdraw(_ ticket: ServerTicket) -> ArrivalEffects {
        guard let index = parked.firstIndex(where: { $0.ticket == ticket }) else {
            var effects = ArrivalEffects()
            switch pacers[ticket] {
            case .awaitingAnswer?: pacers[ticket] = .withdrawnBeforeFlow
            case .flowing(let task, _)?: effects.timers.append(LongPollTimer(cancel: { task.cancel() }))
            case .withdrawnBeforeFlow?, nil: break
            }
            return effects
        }
        let entry = parked.remove(at: index)
        if !entry.connectionClosed {
            close(entry.exchange, as: .withdrawn)
        }
        var effects = ArrivalEffects(delivery: Delivery(reply: entry.reply, value: .refused(.cancelled)))
        effects.timers = entry.timer.map { [$0] } ?? []
        return effects
    }

    /// Records the end of every parked request whose caller is `scope`; the entries stay parked, unanswered.
    mutating func closeConnections(of scope: CrashScope) {
        for index in parked.indices where parked[index].caller === scope && !parked[index].connectionClosed {
            close(parked[index].exchange, as: .callerDied)
            parked[index].connectionClosed = true
        }
    }

    /// Records how the exchange `id` ended.
    private mutating func close(_ id: ServerExchangeID, as disposition: ExchangeDisposition) {
        events += 1
        log[id.position].disposition = disposition
        log[id.position].closed = events
    }

    /// Counts the arrival `id` for every waiter whose match names it, and returns the waits it completes.
    private mutating func countForWaiters(_ id: ServerExchangeID) -> [WaiterResumption] {
        let request = log[id.position].request
        var resumed: [WaiterResumption] = []
        for ticket in waiters.keys.sorted() {
            guard var waiter = waiters[ticket], waiter.match.matches(request) else {
                continue
            }
            waiter.remaining -= 1
            if waiter.remaining > 0 {
                waiters[ticket] = waiter
            } else {
                waiters[ticket] = nil
                resumed.append(WaiterResumption(resumer: waiter.resumer, wait: .arrived(exchange(at: id))))
            }
        }
        return resumed
    }

    /// The most requests `match` names that were open at once.
    func peakInFlight(matching match: RequestPattern) -> Int {
        let steps = log.filter { match.matches($0.request) }.flatMap { record -> [InFlightStep] in
            [InFlightStep(event: record.opened, change: 1)]
                + (record.closed.map { [InFlightStep(event: $0, change: -1)] } ?? [])
        }
        var open = 0
        var peak = 0
        for step in steps.sorted(by: { $0.event < $1.event }) {
            open += step.change
            peak = max(peak, open)
        }
        return peak
    }
}

/// How a new request is handled.
private enum Decision {
    /// Answered now by `source`.
    case answer(ServerOutcome, AnswerSource)
    /// Parked, under the long-poll rule when it applies.
    case park
    /// Parked because a route said so: the long-poll rule does not apply.
    case parkForRoute
}

/// One change of the in-flight count.
private struct InFlightStep {
    /// The log event.
    let event: Int
    /// `+1` at an arrival, `-1` at an end.
    let change: Int
}
