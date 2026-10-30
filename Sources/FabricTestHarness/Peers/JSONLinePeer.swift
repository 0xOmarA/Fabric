package import FabricJSON
internal import Foundation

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
package final class JSONLinePeer: Sendable {
    /// The counterpart process.
    package let process: ManagedProcess

    /// Parsed output, waiters and the id counter.
    private let inbox: PeerInbox

    /// Talks to `process`, which must have been launched with `ProcessInput.commands` and
    /// `ProcessOutput.lines`.
    package init(process: ManagedProcess) {
        self.process = process
        let inbox = PeerInbox()
        self.inbox = inbox
        process.output.watch(
            LineWatcher(
                onLine: { line in
                    inbox.receive(line)
                    return .keepWatching
                },
                onEnd: { inbox.end() }))
    }

    /// Sends `command` and returns the `result` of its answer, waiting for it as long as the counterpart runs.
    ///
    /// A counterpart that answers `ok: false` becomes `HarnessFailure.counterpart`; one whose output ends first
    /// (it died) becomes `HarnessFailure.processExited` with its log tail.
    package func send(_ command: String, _ arguments: JSONValue = [:]) async throws(HarnessFailure) -> JSONView {
        let identifier = inbox.nextIdentifier()
        let message: JSONValue = ["id": .number(JSONNumber(identifier)), "cmd": .string(command), "args": arguments]
        try process.send(line: String(decoding: message.encoded(), as: UTF8.self))
        let answer = await PendingWaits.shared.awaiting("\(process.name) to answer \(command) (command \(identifier))") {
            await inbox.answer(to: identifier)
        }
        switch answer {
        case .arrived(let answer):
            return try answer.result()
        case .ended:
            throw await exitFailure()
        case .cancelled:
            throw .cancelled(what: "\(process.name) to answer \(command)")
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
            let arrival = await PendingWaits.shared.awaiting("\(process.name) event \(name) (from event \(position))") {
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
                throw .cancelled(what: "\(process.name) event \(name)")
            }
        }
    }

    /// Asks the counterpart to shut down by closing its standard input, which is its lifeline, and returns once it
    /// is gone, also when the calling task is cancelled (`ManagedProcess.exited()`). A counterpart a test froze with
    /// `SIGSTOP` is let run first, so it can read the end of its input.
    ///
    /// A counterpart whose exit waits for another one's (an agent host standing by on the app host's `app.lock`
    /// quits only once the app has) is stopped with the others through `stop(together:)` instead.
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
    package static func stop(together peers: [JSONLinePeer]) async {
        for peer in peers {
            peer.process.send(.resume)
            peer.process.closeInput()
        }
        for peer in peers {
            _ = await peer.process.exited()
        }
    }

    /// The failure of a wait whose counterpart's output ended: its exit, once the kernel reported it, and its log.
    private func exitFailure() async -> HarnessFailure {
        let exit = await process.exited()
        return .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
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
}
