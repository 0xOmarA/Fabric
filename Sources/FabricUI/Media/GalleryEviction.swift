package import FabricPresentation
package import FabricCore
package import FabricMedia

/// Where a gallery sends the content URIs of redacted files so their cached bytes go.
///
/// A redaction evicts every cached representation of the redacted event's media from disk and memory
/// (MEDIA-09); `MediaRepository` does it, and the protocol lets tests record what a gallery asked for.
nonisolated package protocol MediaEvicting: Sendable {
    /// Evicts every cached representation of the content at `uris`.
    func evict(_ uris: [MxcUri]) async throws(MediaStorageFailure)
}

/// The account's media repository evicts.
extension MediaRepository: MediaEvicting {}

/// The files a gallery has listed, by event, so a redaction can be turned into the URIs to evict.
///
/// A redacted event keeps none of its content, so the URIs of a redacted file are known only from the time the
/// gallery listed it; the ledger remembers them from then until the redaction shows up in a read. It is a pure
/// value with one operation per step, which keeps the rule "evict exactly what was listed and has been redacted,
/// once" testable without a store.
nonisolated package struct ListedFiles: Sendable, Equatable {
    /// The URIs of every file listed, by event.
    private var listed: [EventId: [MxcUri]] = [:]

    /// A ledger with nothing listed.
    package init() {}

    /// Takes one read: remembers the files it lists, and returns the URIs of the files that were listed before and
    /// that the read reports redacted. Those files leave the ledger, so they are evicted once.
    package mutating func settle(listing entries: [MediaItem], redacted: Set<EventId>) -> [MxcUri] {
        var evict: [MxcUri] = []
        for event in redacted.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let uris = listed.removeValue(forKey: event) else {
                continue
            }
            evict.append(contentsOf: uris)
        }
        for entry in entries where !redacted.contains(entry.id) {
            listed[entry.id] = entry.uris
        }
        return evict
    }

    /// How many files are remembered.
    package var count: Int {
        listed.count
    }
}
