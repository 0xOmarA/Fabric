/// The tracked shapes L22 must tolerate (BB 3.7): discarding tracked groups in stream loops, a tracked group that
/// takes back one child per pass, and a tracked discarding group of a child that shadows the outer group's name.
package struct Listener {
    /// Serves every connection; each child is freed as it ends.
    package func run(connections: TrackedStream<Connection>) async {
        await withTrackedDiscardingTaskGroup(in: .untracked) { group in
            for await connection in connections {
                group.addTask("connection.serve") { await connection.serve() }
            }
        }
    }

    /// Answers every request; a throwing child cancels the rest.
    package func answer(_ requests: TrackedStream<Request>) async throws {
        try await withTrackedThrowingDiscardingTaskGroup(in: .untracked) { group in
            for await request in requests {
                group.addTask("request.answer") { try await request.answer() }
            }
        }
    }

    /// Relays every line, taking back one child per pass.
    package func relay(_ lines: TrackedStream<String>) async {
        await withTrackedTaskGroup(in: .untracked, of: Void.self) { group in
            for await line in lines {
                group.addTask("line.relay") { _ = line }
                await group.next()
            }
        }
    }

    /// A tracked group that drains itself, whose child loops on a tracked discarding group also named `group`.
    package func nested(_ lines: TrackedStream<String>) async throws {
        try await withTrackedThrowingTaskGroup(in: .untracked, of: Void.self) { group in
            group.addTask("lines.serve") {
                await withTrackedDiscardingTaskGroup(in: .untracked) { group in
                    for await line in lines {
                        group.addTask("line.serve") { _ = line }
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}
