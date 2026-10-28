/// A plain group whose child type is inferred, so the call has only its trailing closure; inside it, a discarding
/// group of a child shadows the name `group` and is no concern of the outer one.
enum EventRelay {
    /// Relays every event.
    static func relay(_ events: AsyncStream<Int>, _ lines: AsyncStream<String>) async {
        await withTaskGroup { group in
            group.addTask {
                await withDiscardingTaskGroup { group in
                    for await line in lines {
                        group.addTask { _ = line }
                    }
                }
            }
            for await event in events {
                group.addTask { _ = event }
            }
        }
    }
}
