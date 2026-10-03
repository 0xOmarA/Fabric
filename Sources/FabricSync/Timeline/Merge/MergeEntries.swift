internal import FabricCore
internal import FabricStore

/// One event of the batch with where it is placed.
struct BatchEntry {
    /// The event.
    let event: BatchEvent
    /// Its interned integer.
    let nid: EventNid
    /// Its slot, once placed.
    let position: SlotPosition?
    /// Whether it was placed before the merge or by which run of the merge.
    let origin: EntryOrigin

    /// The entry at a new position (an island fold re-keyed it).
    func moved(to position: SlotPosition?) -> BatchEntry {
        BatchEntry(event: event, nid: nid, position: position, origin: origin)
    }
}

/// Where a batch entry's slot came from.
enum EntryOrigin: Equatable {
    /// Not placed yet; becomes a run once placed.
    case unknown
    /// Placed before this merge.
    case known
    /// Placed by the run of this index: entries of one run are adjacent by construction.
    case run(Int)
}

/// Where a batch without known events goes (DC 7.3 step 2, "at the site").
enum RunSite {
    /// After the last item of a sequence: main's live end, or a new island.
    case endOf(SequenceID, SequenceRole)
    /// At a gap's newer side for a backward page (right after it), its older side for a forward page.
    case besideGap(GapID, PaginationDirection)
    /// Nowhere: the caller has established that the batch holds a known event.
    case knownEventsOnly
}

/// A place between two keys of a sequence where new items go.
struct Insertion {
    /// The sequence.
    let sequence: SequenceID
    /// Its role.
    let role: SequenceRole
    /// The lower bound.
    let lower: KeyBound
    /// The upper bound.
    let upper: KeyBound
    /// Which bound new keys hug.
    let packing: KeyPacking
}

/// Copies of a gap record with one part changed, for the merge's rewrites.
extension GapRecord {
    /// The record in another sequence.
    func moved(to sequence: SequenceID) -> GapRecord {
        GapRecord(
            id: id, sequence: sequence, tokens: tokens, cause: cause, fill: fill, attempts: attempts, createdCommit: createdCommit)
    }

    /// The record with other tokens and cause.
    func rewritten(tokens: GapTokens, cause: GapCause) -> GapRecord {
        GapRecord(id: id, sequence: sequence, tokens: tokens, cause: cause, fill: fill, attempts: attempts, createdCommit: createdCommit)
    }
}
