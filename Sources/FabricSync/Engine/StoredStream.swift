package import FabricCore
package import FabricStore

/// What a store shows of its stream to a process that has not heard from the server since (DC 6.3; STARTUP-06): the
/// freshness a reader of the store may claim by itself. A store never claims `live`, because only a response this
/// process's engine applied says the position is the server's latest answer; so the window drawn from the store before
/// the first frame reads `catchingUp`, never stored data shown as current, and a new engine run says the same until
/// its first response is applied.
///
/// ```swift
/// let stream = try await StoredStream.read(from: readers)   // the app composition's seed of the freshness board
/// board.seed(stream.freshness, for: account)
/// ```
package enum StoredStream: Sendable, Equatable {
    /// No skeleton's final segment committed: nothing was ever loaded.
    case neverLoaded
    /// The first sync committed; read at this commit, with nothing yet saying the position is current.
    case loaded(at: CommitSeq)

    /// The stream a snapshot at `commit` shows with `position` and `lifecycle`: a store without a position, or one whose
    /// skeleton has not finished (`creating`, `awaitingFirstSync`), was never loaded.
    package init(position: StoredStreamPosition, lifecycle: StoreLifecycle, commit: CommitSeq) {
        switch (position, lifecycle) {
        case (.notStarted, _), (_, .awaitingFirstSync), (_, .creating): self = .neverLoaded
        case (.stored, .initialized), (.stored, .retired): self = .loaded(at: commit)
        }
    }

    /// The stream `readers` show now, the position and the lifecycle read in one snapshot.
    package static func read(from readers: ReaderPool) async throws(StoreFailure) -> StoredStream {
        let read = try await readers.read { snapshot throws(StoreFailure) in
            StoredStreamRead(position: try snapshot.streamPosition(), lifecycle: try snapshot.storeMeta().lifecycle)
        }
        return StoredStream(position: read.value.position, lifecycle: read.value.lifecycle, commit: read.version.commitSeq)
    }

    /// The freshness the store alone shows: `neverLoaded`, or `catchingUp` since the commit it was read at.
    package var freshness: StreamFreshness {
        switch self {
        case .neverLoaded: .neverLoaded
        case .loaded(let commit): .catchingUp(since: commit)
        }
    }
}

/// One snapshot's reading of the stream.
private struct StoredStreamRead: Sendable {
    /// The stored position.
    let position: StoredStreamPosition
    /// The store's lifecycle.
    let lifecycle: StoreLifecycle
}
