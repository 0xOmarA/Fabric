package import FabricJSON
internal import Foundation
internal import Synchronization

/// One counterpart process spoken to over JSON lines (ES 1.13.2): commands on its standard input, answers and
/// events on its standard output, logs on its standard error.
///
/// ```
/// → {"id": 7, "cmd": "send_text", "args": {"room": "!r:fabric.test", "body": "hi"}}
/// ← {"id": 7, "ok": true, "result": {"event_id": "$e"}}
/// ← {"id": 8, "ok": false, "error": {"kind": "matrix", "errcode": "M_FORBIDDEN", "status": 403}}
/// ← {"event": "room_message", "data": {...}}
/// ```
///
/// Output is buffered from launch (`ManagedProcess.output`), so an event that happened before the test first
/// looks is still there. Answers are found by id, events by name and predicate; nothing is consumed, so two
/// assertions can look at the same event.
///
/// Nothing polls (ES 1.13.2): the peer watches its process's output, parses each line as it arrives and resumes the
/// caller waiting for that answer id or event name. When the output ends (the counterpart died), every waiting
/// caller fails with the process's exit and log tail. There is no per-wait deadline; a counterpart that never
/// answers is a hang the runner's no-progress watchdog reports, naming the command or event from the pending-wait
/// registry (`PendingWaits`), and cancelling the waiting task ends the wait with `HarnessFailure.cancelled`.
///
/// A counterpart is either a process of its own or one peer of a `PeerHost`, the one Python process that hosts the
/// nio peers of a test process. A hosted peer names itself in every line it sends (`"peer"`), receives only the
/// lines its host routed to it, and stops by closing itself on the host (`close_peer`), which keeps running for the
/// other peers; a wait that reaches it afterwards fails with `HarnessFailure.peerClosed`.
package final class JSONLinePeer: Sendable {
    /// The counterpart process: the peer's own, or its host's.
    package let process: ManagedProcess

    /// Parsed output, waiters and the id counter.
    private let inbox: PeerInbox
    /// Whether the peer is a process of its own or a peer on a host.
    private let placement: Placement

    /// Talks to `process`, which must have been launched with `ProcessInput.commands` and
    /// `ProcessOutput.lines`.
    package init(process: ManagedProcess) {
        self.process = process
        let inbox = PeerInbox()
        self.inbox = inbox
        placement = .ownProcess
        process.output.watch(
            LineWatcher(
                onLine: { line in
                    inbox.receive(line)
                    return .keepWatching
                },
                onEnd: { inbox.end() }))
    }

    /// Talks to the peer `channel` names on its host, through `inbox`, to which the host routes that peer's lines.
    init(hostedOn channel: HostedChannel, inbox: PeerInbox) {
        process = channel.host.process
        self.inbox = inbox
        placement = .hosted(channel)
    }

    /// Sends `command` and returns the `result` of its answer, waiting for it as long as the counterpart runs.
    ///
    /// A counterpart that answers `ok: false` becomes `HarnessFailure.counterpart`; one whose output ends first
    /// (it died) becomes `HarnessFailure.processExited` with its log tail. So does one whose input no longer takes the
    /// command (it died or its input was closed, and the write failed): the failure waits for that exit instead of
    /// reporting the failed write, so a command to a counterpart that is ending fails the same way however the end and
    /// the write interleave.
    package func send(_ command: String, _ arguments: JSONValue = [:]) async throws(HarnessFailure) -> JSONView {
        let identifier = inbox.nextIdentifier()
        do {
            try process.send(line: line(identifier: identifier, command: command, arguments: arguments))
        } catch {
            throw await writeFailure(error)
        }
        let answer = await PendingWaits.shared.awaiting("\(counterpartName) to answer \(command) (command \(identifier))") {
            await inbox.answer(to: identifier)
        }
        switch answer {
        case .arrived(let answer):
            return try answer.result()
        case .ended:
            throw await exitFailure()
        case .cancelled:
            throw .cancelled(what: "\(counterpartName) to answer \(command)")
        }
    }

    /// The counterpart's name in its pending waits and cancellations: the process's for a peer with a process of its
    /// own, the channel's for a hosted peer ("1:@alice:fabric.test"). Every peer of a `PeerHost` shares the host's
    /// process, and command ids count per peer, so naming a hosted peer's wait after the process would give alice's
    /// and bob's waits the same words and leave a hang report unable to say which peer hung.
    private var counterpartName: String {
        switch placement {
        case .ownProcess:
            process.name
        case .hosted(let channel):
            channel.name
        }
    }

    /// Every event received so far, in arrival order.
    package var events: [PeerEvent] {
        inbox.events
    }

    /// The events named `name` received so far.
    package func events(named name: String) -> [PeerEvent] {
        events.filter { $0.name == name }
    }

    /// Waits for an event named `name` whose data satisfies `predicate`, and returns it; an event that arrived
    /// before the call counts.
    ///
    /// Each event of that name is checked once, as it arrives; a counterpart whose output ends first fails the
    /// wait with its exit and log tail.
    package func waitForEvent(
        named name: String, where predicate: (JSONView) -> Bool = { _ in true }
    ) async throws(HarnessFailure) -> PeerEvent {
        var position = 0
        while true {
            let arrival = await PendingWaits.shared.awaiting("\(counterpartName) event \(name) (from event \(position))") {
                await inbox.event(named: name, from: position)
            }
            switch arrival {
            case .arrived(let event, let index):
                if predicate(event.data) {
                    return event
                }
                position = index + 1
            case .ended:
                throw await exitFailure()
            case .cancelled:
                throw .cancelled(what: "\(counterpartName) event \(name)")
            }
        }
    }

    /// Asks the counterpart to shut down by closing its standard input, which is its lifeline, and returns once it
    /// is gone, also when the calling task is cancelled (`ManagedProcess.exited()`). A counterpart a test froze with
    /// `SIGSTOP` is let run first, so it can read the end of its input.
    ///
    /// A counterpart whose exit waits for another one's (an agent host standing by on the app host's `app.lock`
    /// quits only once the app has) is stopped with the others through `stop(together:)` instead. A peer on a
    /// `PeerHost` is closed on its host instead, which keeps running (`stop(together:)`).
    package func stop() async {
        await Self.stop(together: [self])
    }

    /// Stops `peers` as `stop()` does, but closes every one's input before it waits for any exit, and returns once
    /// all are gone.
    ///
    /// Counterparts that wait for each other while they shut down then all end, in whatever order they were
    /// started: an agent host whose account stands by on `app.lock` ends its lock wait only when the app host quits
    /// (`HostProcess`), so stopping the agent alone first would wait for good. There is no deadline: each exit
    /// follows from the closed inputs alone.
    ///
    /// A hosted peer is closed on its host instead (`close_peer`): its client stops and its store folder goes, and the
    /// call returns once the host answered (or ended), while the host runs on for its other peers.
    package static func stop(together peers: [JSONLinePeer]) async {
        var closings: [HostedClosing] = []
        for peer in peers {
            switch peer.placement {
            case .ownProcess:
                peer.process.send(.resume)
                peer.process.closeInput()
            case .hosted(let channel):
                if let closing = peer.requestClose(channel) {
                    closings.append(closing)
                }
            }
        }
        for closing in closings {
            await closing.peer.finishClose(closing)
        }
        for peer in peers {
            if case .ownProcess = peer.placement {
                _ = await peer.process.exited()
            }
        }
    }

    /// One command line: the hosted peer's name goes in every line, so its host knows which peer it is for.
    private func line(identifier: Int, command: String, arguments: JSONValue) -> String {
        let message: JSONValue =
            switch placement {
            case .ownProcess:
                ["id": .number(JSONNumber(identifier)), "cmd": .string(command), "args": arguments]
            case .hosted(let channel):
                ["id": .number(JSONNumber(identifier)), "peer": .string(channel.name), "cmd": .string(command), "args": arguments]
            }
        return String(decoding: message.encoded(), as: UTF8.self)
    }

    /// Sends `close_peer` for this hosted peer, once: `nil` when it is already closing, or when the host is gone and
    /// the close is done at once.
    private func requestClose(_ channel: HostedChannel) -> HostedClosing? {
        guard channel.beginClosing() else {
            return nil
        }
        let identifier = inbox.nextIdentifier()
        do {
            try process.send(line: line(identifier: identifier, command: "close_peer", arguments: [:]))
        } catch {
            /* HarnessFailure: the host's input is closed, so the host is ending and takes the peer with it. */
            finishClose(channel)
            return nil
        }
        return HostedClosing(peer: self, channel: channel, identifier: identifier)
    }

    /// Waits for the host's answer to `closing`'s `close_peer` (or its end), then ends the peer's waits.
    private func finishClose(_ closing: HostedClosing) async {
        _ = await inbox.answer(to: closing.identifier)
        finishClose(closing.channel)
    }

    /// Marks the hosted peer closed, takes it off its host's routes and ends every wait on it with `peerClosed`.
    private func finishClose(_ channel: HostedChannel) {
        channel.markClosed()
        channel.host.unroute(channel.name)
        inbox.end()
    }

    /// The failure of a command whose write failed with `failure`: a write the counterpart's input refused (a closed
    /// pipe, a closed input) means the counterpart is ending, so it fails with that end (`exitFailure`); any other
    /// failure is reported as it is.
    private func writeFailure(_ failure: HarnessFailure) async -> HarnessFailure {
        switch failure {
        case .transport:
            return await exitFailure()
        default:
            return failure
        }
    }

    /// The failure of a wait whose counterpart's output ended: its exit, once the kernel reported it, and its log;
    /// or, for a hosted peer the test closed, `peerClosed`.
    private func exitFailure() async -> HarnessFailure {
        if case .hosted(let channel) = placement, channel.isClosed {
            return .peerClosed(name: channel.name)
        }
        let exit = await process.exited()
        return .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
    }

    /// Where the counterpart runs.
    private enum Placement: Sendable {
        /// A process of its own, whose output is all its own.
        case ownProcess
        /// A peer on a `PeerHost`.
        case hosted(HostedChannel)
    }

    /// A `close_peer` sent and not yet answered.
    private struct HostedClosing: Sendable {
        /// The peer being closed.
        let peer: JSONLinePeer
        /// Its channel.
        let channel: HostedChannel
        /// The id of the `close_peer` line.
        let identifier: Int
    }

    /// One answer line.
    struct Answer: Sendable {
        /// The whole line.
        let document: JSONDocument

        /// The `result` of a successful answer, or the failure of an unsuccessful one.
        func result() throws(HarnessFailure) -> JSONView {
            let root = document.root
            do {
                if try root.member("ok").bool() {
                    return try root.member("result")
                }
                let error = try root.member("error")
                throw HarnessFailure.counterpart(
                    CounterpartFailure(
                        kind: CounterpartFailure.Kind(wire: try error.decode(String.self, at: "kind")),
                        message: (try? error.decode(String.self, at: "message")) ?? "",
                        errcode: try? error.decode(String.self, at: "errcode"),
                        status: (try? error.member("status").int64()).map(Int.init)))
            } catch let failure as HarnessFailure {
                throw failure
            } catch {
                /* JSONDecodingError: the answer line is not the documented shape. */
                throw .malformed(what: "answer line", reason: "\(error)")
            }
        }
    }
}

/// An event a counterpart emitted on its own (a message arrived, an invite came in).
package struct PeerEvent: Sendable {
    /// The event name, such as `room_message`.
    package let name: String
    /// The event's `data` object.
    package let data: JSONView

    /// An event from its name and data: a counterpart's line as parsed here, or an in-process host's event (the
    /// system suites' `HostRig` members share this type with `FabricHost` processes).
    package init(name: String, data: JSONView) {
        self.name = name
        self.data = data
    }
}

/// A hosted peer's name on its `PeerHost` and whether the test closed it.
final class HostedChannel: Sendable {
    /// The host the peer lives on.
    let host: PeerHost
    /// The peer's name on the host, carried by every line to and from it.
    let name: String
    /// Whether the peer is open, being closed, or closed.
    private let state = Mutex(ChannelState.open)

    /// The channel of the peer `name` on `host`.
    init(host: PeerHost, name: String) {
        self.host = host
        self.name = name
    }

    /// Moves an open peer to closing and returns `true`; `false` when a close already began.
    func beginClosing() -> Bool {
        state.withLock { state in
            guard state == .open else {
                return false
            }
            state = .closing
            return true
        }
    }

    /// Records that the peer is closed.
    func markClosed() {
        state.withLock { $0 = .closed }
    }

    /// Whether the test closed the peer.
    var isClosed: Bool {
        state.withLock { $0 == .closed }
    }

    /// Where a hosted peer is in its life.
    private enum ChannelState: Equatable {
        /// Commands go to it.
        case open
        /// `close_peer` was sent; its answer has not arrived.
        case closing
        /// The host closed it; nothing more arrives for it.
        case closed
    }
}
