/// The time kernel may use raw groups (L23's exemption), so its remedy is the standard discarding group.
enum Ticker {
    /// Fires every tick in its own child.
    static func fire(_ ticks: AsyncStream<Int>) async {
        await withTaskGroup(of: Void.self) { group in
            for await tick in ticks {
                group.addTask { _ = tick }
            }
        }
    }
}
