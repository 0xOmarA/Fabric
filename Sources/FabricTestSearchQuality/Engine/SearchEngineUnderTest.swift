/// What the yardstick measures: any search engine, today's or a prototype, behind one small protocol. An engine is
/// built from a `Corpus` by its own code (it indexes `Message.text` of every message; never `MessageHistory`'s earlier
/// words), then answers one page at a time. Nothing here imports production code, so a prototype in test code adopts
/// it with `import FabricTestSearchQuality` alone.
///
/// ```swift
/// struct MyEngine: SearchEngineUnderTest {
///     init(corpus: Corpus) { ... }
///     func page(_ request: YardstickRequest) async throws -> YardstickPage { ... }
/// }
/// let run = try await YardstickRun.measure(MyEngine(corpus: corpus), on: corpus)
/// ```
package protocol SearchEngineUnderTest: Sendable {
    /// One page of results for `request`. The query text is what the viewer typed, modifiers included (`from:@dkim`,
    /// `in:#infra`, `before:2025-06-01`, `-draft`, `"a phrase"`); an engine that does not understand a modifier
    /// treats it however it does today, and the yardstick judges what comes back.
    func page(_ request: YardstickRequest) async throws -> YardstickPage
}

/// One page request.
package struct YardstickRequest: Sendable, Hashable {
    /// What the viewer typed.
    package let query: String
    /// The order asked for.
    package let order: YardstickOrder
    /// Where the page starts: nil for the first page, else the `next` of the page before.
    package let after: YardstickCursor?

    /// A request of these parts.
    package init(query: String, order: YardstickOrder = .relevant, after: YardstickCursor? = nil) {
        self.query = query
        self.order = order
        self.after = after
    }
}

/// The orders a viewer can ask for (bar rule 3: "Most relevant" by default, with "Newest" and "Oldest").
package enum YardstickOrder: Sendable, Hashable, CaseIterable {
    /// Most relevant first.
    case relevant
    /// Newest message first.
    case newest
    /// Oldest message first.
    case oldest
}

/// An engine's own continuation, opaque to the yardstick.
package struct YardstickCursor: Sendable, Hashable {
    /// Whatever the engine needs to find the next page.
    package let token: String

    /// A cursor holding `token`.
    package init(token: String) {
        self.token = token
    }
}

/// One page of results.
package struct YardstickPage: Sendable, Hashable {
    /// The hits in the engine's order.
    package let hits: [YardstickHit]
    /// The next page's cursor, or nil when there are no more results.
    package let next: YardstickCursor?
    /// What the page cost.
    package let work: CountedWork
    /// What was not searched (C4): one entry per conversation of the scope that this Mac does not hold whole; none
    /// when everything in scope was searched.
    package let coverage: [YardstickCoverage]

    /// A page of these parts.
    package init(hits: [YardstickHit], next: YardstickCursor?, work: CountedWork, coverage: [YardstickCoverage] = []) {
        self.hits = hits
        self.next = next
        self.work = work
        self.coverage = coverage
    }
}

/// One incomplete conversation of a page's coverage note (C4, C6).
package struct YardstickCoverage: Sendable, Hashable {
    /// The conversation.
    package let conversation: ConversationID
    /// The time of the oldest message searched, when older history is not on this Mac; nil when its history is whole.
    package let searchedBackTo: Int64?
    /// Messages stored but waiting for keys.
    package let waitingForKeys: Int
    /// Messages stored that will never be readable.
    package let neverReadable: Int

    /// An entry of these parts.
    package init(conversation: ConversationID, searchedBackTo: Int64?, waitingForKeys: Int, neverReadable: Int) {
        self.conversation = conversation
        self.searchedBackTo = searchedBackTo
        self.waitingForKeys = waitingForKeys
        self.neverReadable = neverReadable
    }
}

/// One result: the message and the ranges of its `text` the row marks as matched.
package struct YardstickHit: Sendable, Hashable {
    /// The message.
    package let message: MessageID
    /// The marked ranges, in UTF-16 code units of `Message.text` (what AppKit's text ranges count).
    package let marks: [MarkedRange]

    /// A hit of these parts.
    package init(message: MessageID, marks: [MarkedRange]) {
        self.message = message
        self.marks = marks
    }
}

/// A marked range of a message's text, in UTF-16 code units.
package struct MarkedRange: Sendable, Hashable, Comparable {
    /// The first code unit.
    package let start: Int
    /// How many code units.
    package let length: Int

    /// A range of these parts.
    package init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }

    /// One past the last code unit.
    package var end: Int { start + length }

    /// By start, then length.
    package static func < (lhs: Self, rhs: Self) -> Bool { (lhs.start, lhs.length) < (rhs.start, rhs.length) }
}

/// The counted work of one page (`docs/architecture/20-data-core.md` section 17: a speed budget is proven by counted
/// work, never by a clock). Each engine counts in its own units, the same way at every corpus size, so the yardstick
/// compares an engine's first page at 10,000 against 100,000 and 1,000,000 messages; two engines' counts are not
/// comparable. An engine leaves a figure it does not count at 0.
package struct CountedWork: Sendable, Hashable {
    /// Documents or candidates the page read and judged, kept and rejected together.
    package let examined: Int
    /// The engine's inner steps: virtual-machine steps of its statements, postings visited, comparisons made.
    package let steps: Int64
    /// Pages the storage layer was asked for (SQLite's pager): FTS5's own reads, which statement steps do not see.
    package let pageRequests: Int64
    /// Matches the page scored to rank them, kept or not.
    package let matchesScored: Int

    /// Work of these counts.
    package init(examined: Int, steps: Int64, pageRequests: Int64 = 0, matchesScored: Int = 0) {
        self.examined = examined
        self.steps = steps
        self.pageRequests = pageRequests
        self.matchesScored = matchesScored
    }

    /// No work.
    package static let none = CountedWork(examined: 0, steps: 0)
}
