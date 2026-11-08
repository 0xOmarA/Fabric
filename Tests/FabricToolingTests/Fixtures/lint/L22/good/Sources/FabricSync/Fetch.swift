/// The shapes L22 must tolerate.
enum Fetch {
    /// A fan-out whose results are collected after the loop.
    static func all(_ rooms: [Int]) async -> [Int] {
        await withTaskGroup(of: Int.self) { group in
            for room in rooms {
                group.addTask { room }
            }
            var results: [Int] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
    }

    /// A sliding window: the first loop fills it, the second refills it as children end.
    static func window(_ count: Int, width: Int) async throws -> Int {
        try await withThrowingTaskGroup(of: Int.self) { group in
            var next = 0
            while next < min(width, count) {
                let index = next
                group.addTask { index }
                next += 1
            }
            var total = 0
            while let finished = try await group.next() {
                total += finished
                if next < count {
                    let launched = next
                    group.addTask { launched }
                    next += 1
                }
            }
            return total
        }
    }

    /// A stream loop that takes back one child per pass.
    static func relay(_ lines: AsyncStream<String>) async {
        await withTaskGroup(of: Void.self) { group in
            for await line in lines {
                group.addTask { _ = line }
                await group.next()
            }
        }
    }

    /// A plain group whose child runs a loop on a discarding group of its own, and a loop whose `for:` label and
    /// strings mention groups: "withTaskGroup { for await x in y { group.addTask {} } }".
    static func nested(_ lines: AsyncStream<String>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withDiscardingTaskGroup { inner in
                    for await line in lines {
                        inner.addTask { _ = line }
                    }
                }
            }
            // for await x in lines { group.addTask {} }
            log(for: "loop")
            await group.waitForAll()
        }
    }
}

/// Inferred group types: a discarding group called with only its trailing closure, inside a plain group that drains
/// itself, both naming their group `group`.
enum Relay {
    /// Relays every line.
    static func relay(_ lines: AsyncStream<String>) async {
        await withTaskGroup { group in
            group.addTask {
                await withDiscardingTaskGroup { group in
                    for await line in lines {
                        group.addTask { _ = line }
                    }
                }
            }
            await group.waitForAll()
        }
    }
}
