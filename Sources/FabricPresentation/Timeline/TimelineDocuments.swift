internal import FabricCore
internal import FabricRichText
internal import Synchronization

/// Reuse the expensive HTML parse while a timeline refreshes or a recent room reopens.
/// One per account's warm windows. Only the sanitized document is reusable: the latest
/// snapshot still determines the revision, disclosure, author, mentions and relations.
/// The plain fallback is evaluated anew even on a hit.
nonisolated final class TimelineDocuments: Sendable {
    private struct Entry {
        let html: String
        let document: RichDocument
        var use: UInt64
    }

    private struct State {
        var entries: [EventId: Entry] = [:]
        var bytes = 0
        var clock: UInt64 = 0
        var parses = 0
    }

    private let state = Mutex(State())
    private let byteLimit: Int
    private let countLimit: Int

    init(byteLimit: Int = 512 << 10, countLimit: Int = 128) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    func document(html: String, for event: EventId) -> RichDocument {
        // Canonically equal Swift strings can have different UTF-16 offsets for
        // selection or different source bytes in an address. Require exact bytes.
        let cached = state.withLock { state -> RichDocument? in
            guard var entry = state.entries[event], entry.html.utf8.elementsEqual(html.utf8) else { return nil }
            state.clock &+= 1
            entry.use = state.clock
            state.entries[event] = entry
            return entry.document
        }
        if let cached { return cached }

        // An opening, a live update and a thread can run at once. Parse outside the
        // lock. A late insertion can only serve another read of the exact same HTML.
        let document = RichContent.document(html: html)
        let bytes = html.utf8.count
        state.withLock { state in
            state.parses += 1
            if let previous = state.entries.removeValue(forKey: event) { state.bytes -= previous.html.utf8.count }
            guard bytes <= byteLimit, countLimit > 0 else { return }
            while state.bytes + bytes > byteLimit || state.entries.count >= countLimit {
                guard let oldest = state.entries.min(by: { $0.value.use < $1.value.use }) else { break }
                state.entries[oldest.key] = nil
                state.bytes -= oldest.value.html.utf8.count
            }
            state.clock &+= 1
            state.entries[event] = Entry(html: html, document: document, use: state.clock)
            state.bytes += bytes
        }
        return document
    }

    /// Number of HTML parses performed, for work-count tests.
    var parseCount: Int { state.withLock { $0.parses } }
}
