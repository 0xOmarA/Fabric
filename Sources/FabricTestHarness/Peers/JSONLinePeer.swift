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
package final class JSONLinePeer: Sendable {
    /// The counterpart process.
    package let process: ManagedProcess

    /// Parsed output and the id counter.
    private let state = Mutex<State>(State())

    /// Talks to `process`, which must have been launched with `ProcessInput.commands` and
    /// `ProcessOutput.lines`.
    package init(process: ManagedProcess) {
        self.process = process
    }

    /// Sends `command` and returns the `result` of its answer, waiting up to `timeout`.
    ///
    /// A counterpart that answers `ok: false` becomes `HarnessFailure.counterpart`; one that dies first
    /// becomes `HarnessFailure.processExited` with its log tail.
    package func send(
        _ command: String, _ arguments: JSONValue = [:], timeout: Duration = .seconds(60)
    ) async throws(HarnessFailure) -> JSONView {
        let identifier = state.withLock { state in
            defer { state.nextIdentifier += 1 }
            return state.nextIdentifier
        }
        let message: JSONValue = ["id": .number(JSONNumber(identifier)), "cmd": .string(command), "args": arguments]
        try process.send(line: String(decoding: message.encoded(), as: UTF8.self))
        let answer = try await eventuallyFinds("\(process.name) to answer \(command)", timeout: timeout, interval: .milliseconds(2)) {
            () async throws -> Answer? in
            drain()
            if let answer = state.withLock({ $0.answers[identifier] }) {
                return answer
            }
            if let exit = process.exit {
                drain()
                if let answer = state.withLock({ $0.answers[identifier] }) {
                    return answer
                }
                throw HarnessFailure.processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
            }
            return nil
        }
        return try answer.result()
    }

    /// Every event received so far, in arrival order.
    package var events: [PeerEvent] {
        drain()
        return state.withLock { $0.events }
    }

    /// The events named `name` received so far.
    package func events(named name: String) -> [PeerEvent] {
        events.filter { $0.name == name }
    }

    /// Waits for an event named `name` whose data satisfies `predicate`, and returns it.
    package func waitForEvent(
        named name: String, timeout: Duration = .seconds(30), where predicate: (JSONView) -> Bool = { _ in true }
    ) async throws(HarnessFailure) -> PeerEvent {
        try await eventuallyFinds("\(process.name) event \(name)", timeout: timeout, interval: .milliseconds(5)) {
            () async throws -> PeerEvent? in
            let found = events(named: name).first { predicate($0.data) }
            if found == nil, let exit = process.exit {
                throw HarnessFailure.processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
            }
            return found
        }
    }

    /// Asks the counterpart to shut down by closing its standard input, then makes sure it is gone, also when the
    /// calling task is cancelled (`ManagedProcess.waitForExit(timeout:)`).
    package func stop() async {
        process.closeInput()
        if await process.waitForExit(timeout: .seconds(3)) == nil {
            process.send(.kill)
            _ = await process.waitForExit(timeout: .seconds(5))
        }
    }

    /// Parses the output lines that arrived since the last call.
    private func drain() {
        state.withLock { state in
            for line in process.output.lines(from: state.consumedLines) {
                state.consumedLines += 1
                guard let document = try? JSONDocument.parse(Array(line.utf8)) else {
                    continue
                }
                let root = document.root
                if let event = root[JSONKey("event")], let name = try? event.string(), let data = root[JSONKey("data")] {
                    state.events.append(PeerEvent(name: name, data: data))
                } else if let identifier = root[JSONKey("id")].flatMap({ try? $0.int64() }) {
                    state.answers[Int(identifier)] = Answer(document: document)
                }
            }
        }
    }

    /// Parsed output.
    private struct State {
        /// The next command id.
        var nextIdentifier = 1
        /// Output lines already parsed.
        var consumedLines = 0
        /// Answers by command id.
        var answers: [Int: Answer] = [:]
        /// Events in arrival order.
        var events: [PeerEvent] = []
    }

    /// One answer line.
    private struct Answer: Sendable {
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
