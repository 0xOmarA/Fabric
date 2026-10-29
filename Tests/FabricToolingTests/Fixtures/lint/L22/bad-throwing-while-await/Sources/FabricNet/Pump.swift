/// A pump on a throwing group whose loop awaits its source.
enum Pump {
    /// Forwards every chunk.
    static func forward(_ chunks: AsyncThrowingStream<Int, any Error>) async throws {
        try await withThrowingTaskGroup(of: Void.self, returning: Void.self) { group in
            var iterator = chunks.makeAsyncIterator()
            while let chunk = try await iterator.next() {
                group.addTask { _ = chunk }
            }
            try await group.waitForAll()
        }
    }
}
