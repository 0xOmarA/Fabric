internal import Synchronization

/// What a server said when it refused a request, the `error` member of its error body, kept in this process by the
/// request's trace from the moment the answer is classified until the work that sent it settles its end (C-426: a
/// refused password change said only "The server refused the request." although the server had named why).
///
/// At most `capacity` refusals are kept; the oldest goes first, so words nobody takes cost nothing for long.
///
/// ```swift
/// ServerRefusalWords.record(UserText("Password too short"), for: trace)
/// ServerRefusalWords.take(trace)  // UserText("Password too short"), then nil
/// ```
package enum ServerRefusalWords {
    /// The most refusals kept at once.
    package static let capacity = 64

    /// The kept words, oldest first.
    private static let kept = Mutex<[(trace: TraceID, words: UserText)]>([])

    /// Keeps `words` for `trace`, in place of any kept for it before.
    package static func record(_ words: UserText, for trace: TraceID) {
        kept.withLock { table in
            table.removeAll { $0.trace == trace }
            table.append((trace, words))
            if table.count > capacity {
                table.removeFirst(table.count - capacity)
            }
        }
    }

    /// The words kept for `trace`, forgotten here as they are returned; nil when none were kept.
    package static func take(_ trace: TraceID) -> UserText? {
        kept.withLock { table in
            guard let index = table.firstIndex(where: { $0.trace == trace }) else {
                return nil
            }
            return table.remove(at: index).words
        }
    }
}
