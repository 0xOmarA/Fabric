import FabricJSON
import FabricTestHarness

/// `cancel_operation` calls that carry the owner's import while the call runs (agent access 7.3): the gateway's cancel
/// route follows each cancel it submits until the account's owner imported it (`CommandGateway.cancelImportWait`), and a
/// scenario's owner imports only as the test settles the rig, so a test that settled only after the call answered would
/// leave the call waiting for an import it holds back.
extension MCPScenario {
    /// Longer than the gateway waits for the owner to import a cancel (`CommandGateway.cancelImportWait`, 10 s).
    static let longerThanTheImportWait: Duration = .seconds(30)

    /// Calls `cancel_operation` of `operation` and returns its answer. The call runs beside the test, which carries
    /// each cancel the agent submits to the owner: it waits for the agent's `commandsSubmitted` signal, settles the rig
    /// (the owner imports the cancel) and moves the clocks by the commit-signal windows, so the agent reads the owner's
    /// commit; a cancel that met a request on the wire is submitted again, and carried again, until the call answers.
    /// A cancel of a send that never left makes no news at the server, so nothing here waits for the owner's long poll.
    /// `outwaiting` moves the clocks further after each submission, past a wait for an import that cannot come (the owner
    /// stopped).
    func cancelCarryingImports(_ operation: String, through client: MCPClientPeer, outwaiting: Duration = .zero) async throws -> JSONView {
        try await rig.settle()
        let before = agent.events(named: "signal").filter { Self.isSubmission($0.data) }.count
        let (progress, report) = AsyncStream.makeStream(of: CancelProgress.self)
        let call = Task {
            do {
                report.yield(.answered(.success(try await client.callTool("cancel_operation", arguments: ["operation": .string(operation)]))))
            } catch {
                report.yield(.answered(.failure(error)))
            }
        }
        let agent = agent
        let watcher = Task {
            var seen = before
            while !Task.isCancelled {
                var submissions = 0
                let wanted = seen
                _ = try await agent.next(event: "signal") { data in
                    guard Self.isSubmission(data) else {
                        return false
                    }
                    submissions += 1
                    return submissions > wanted
                }
                seen += 1
                report.yield(.submitted)
            }
        }
        defer {
            watcher.cancel()
            call.cancel()
        }
        for await next in progress {
            switch next {
            case .answered(let answer):
                return try answer.get()
            case .submitted:
                try await rig.settle()
                try await rig.advance(by: Self.commitSignalWindows + outwaiting)
            }
        }
        throw CancelCallFailure.noAnswer
    }

    /// Whether a host's `signal` event is a `commandsSubmitted`.
    private static func isSubmission(_ data: JSONView) -> Bool {
        (try? data.decode(String.self, at: "signal")) == "commandsSubmitted"
    }
}

/// What happened while a cancel call ran.
private enum CancelProgress: Sendable {
    /// The call answered, or failed.
    case answered(Result<JSONView, any Error>)
    /// The agent submitted another cancel.
    case submitted
}

/// A cancel call that ended without an answer.
private enum CancelCallFailure: Error {
    /// The progress stream ended first.
    case noAnswer
}
