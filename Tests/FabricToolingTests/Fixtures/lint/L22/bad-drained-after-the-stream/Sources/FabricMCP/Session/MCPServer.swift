/// A server that drains its group only after the connection stream ends: until then every ended connection's child
/// stays allocated.
package struct MCPServer {
    /// Serves every connection.
    package func run(connections: AsyncStream<Connection>) async {
        await withTaskGroup(of: Void.self) { tasks in
            for await connection in connections {
                tasks.addTask { await connection.serve() }
            }
            for await _ in tasks {}
        }
    }
}
