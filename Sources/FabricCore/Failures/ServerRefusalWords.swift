internal import Synchronization

/// What a server said when it refused a request, the `error` member of its error body, kept in this process by the
/// request's trace from the moment the answer is classified until the work that sent it settles its end (C-426: a
/// refused password change said only "The server refused the request." although the server had named why).
///
/// The words are kept with the refusal's error code and handed out only for an end with that same code, so a refusal
/// decided in the app (a guest's `M_GUEST_ACCESS_FORBIDDEN`) never takes the words of an earlier answer of its trace.
/// At most `capacity` refusals are kept; the oldest goes first, so words nobody takes cost nothing for long.
///
/// ```swift
/// ServerRefusalWords.record(UserText("Password too short"), code: "M_WEAK_PASSWORD", for: trace)
/// ServerRefusalWords.take(trace, code: "M_WEAK_PASSWORD")  // UserText("Password too short"), then nil
/// ```
package enum ServerRefusalWords {
    /// The most refusals kept at once.
    package static let capacity = 64

    /// The kept words, oldest first.
    private static let kept = Mutex<[(trace: TraceID, code: String, words: UserText)]>([])

    /// Keeps `words`, said with the error code `code`, for `trace`, in place of any kept for it before.
    package static func record(_ words: UserText, code: String, for trace: TraceID) {
        kept.withLock { table in
            table.removeAll { $0.trace == trace }
            table.append((trace, code, words))
            if table.count > capacity {
                table.removeFirst(table.count - capacity)
            }
        }
    }

    /// The words kept for `trace` when they were said with `code`, forgotten here as they are returned; nil when none
    /// were kept or the kept ones came with another code (they are forgotten too).
    package static func take(_ trace: TraceID, code: String) -> UserText? {
        kept.withLock { table in
            guard let index = table.firstIndex(where: { $0.trace == trace }) else {
                return nil
            }
            let kept = table.remove(at: index)
            return kept.code == code ? kept.words : nil
        }
    }
}

/// What a server said about the account limit it refused a request for (`M_USER_LIMIT_EXCEEDED`'s `can_upgrade` and
/// `info_uri`), as plain facts a store can keep: the queued work that sent the request keeps them with its end, so a form
/// can say "This limit can be raised." and offer the limit's page after the work ended (DESIGN 3.21.3, C-303).
nonisolated package struct RefusalLimit: Sendable, Hashable {
    /// Whether the server says the limit can be raised.
    package let raisable: Bool
    /// The server's page about the limit, as it gave it; nil when it gave none.
    package let info: String?

    /// A limit from its facts.
    package init(raisable: Bool, info: String?) {
        self.raisable = raisable
        self.info = info
    }
}

/// The account limits servers refused requests for, kept in this process by the request's trace as `ServerRefusalWords`
/// keeps the words, until the work that sent the request settles its end.
///
/// ```swift
/// ServerRefusalLimits.record(RefusalLimit(raisable: true, info: "https://example.org/plans"), for: trace)
/// ServerRefusalLimits.take(trace)  // the limit, then nil
/// ```
package enum ServerRefusalLimits {
    /// The kept limits, oldest first.
    private static let kept = Mutex<[(trace: TraceID, limit: RefusalLimit)]>([])

    /// Keeps `limit` for `trace`, in place of any kept for it before.
    package static func record(_ limit: RefusalLimit, for trace: TraceID) {
        kept.withLock { table in
            table.removeAll { $0.trace == trace }
            table.append((trace, limit))
            if table.count > ServerRefusalWords.capacity {
                table.removeFirst(table.count - ServerRefusalWords.capacity)
            }
        }
    }

    /// The limit kept for `trace`, forgotten here as it is returned; nil when none was kept.
    package static func take(_ trace: TraceID) -> RefusalLimit? {
        kept.withLock { table in
            guard let index = table.firstIndex(where: { $0.trace == trace }) else {
                return nil
            }
            return table.remove(at: index).limit
        }
    }
}
