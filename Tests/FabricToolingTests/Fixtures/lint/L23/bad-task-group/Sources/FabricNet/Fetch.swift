/// Fetches both pages at once.
func fetchBoth() async -> [Int] {
    await withTaskGroup(of: Int.self) { group in
        group.addTask { 1 }
        group.addTask { 2 }
        return await group.reduce(into: []) { $0.append($1) }
    }
}

/// Fetches and fails on the first error.
func fetchOrFail() async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {}
        try await group.waitForAll()
    }
}
