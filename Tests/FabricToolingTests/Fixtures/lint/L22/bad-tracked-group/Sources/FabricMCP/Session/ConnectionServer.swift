/// Tracked groups (BB 3.7) wrap a plain group, so a loop that never drains one holds every ended child as a plain
/// group does; the remedy in Sources/ is the tracked discarding group, since L23 refuses the raw one.
package struct ConnectionServer {
    /// Serves every connection on a tracked group the loop never drains.
    package func run(connections: TrackedStream<Connection>) async {
        await withTrackedTaskGroup(in: .untracked, of: Void.self) { group in
            for await connection in connections {
                group.addTask("connection.serve") { await connection.serve() }
            }
        }
    }

    /// Fans requests out on a tracked throwing group whose body never drains it.
    package func answer(_ requests: [Request]) async throws {
        try await withTrackedThrowingTaskGroup(in: .untracked, of: Void.self) { group in
            for request in requests {
                group.addTaskUnlessCancelled("request.answer") { try await request.answer() }
            }
        }
    }
}
