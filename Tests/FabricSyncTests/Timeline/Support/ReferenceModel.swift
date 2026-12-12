import FabricProtocol
import FabricStore
import FabricSync

/// The list-of-lists simulator of DC 7.3 that `mergeMatchesReferenceModel` compares the store against.
///
/// Weaker oracle: written by Fabric's authors from the rules of DC 7.3, on plain arrays with no keys, no SQL
/// and no neighbour queries, so it checks the store's mechanics (order keys, re-keying, neighbour lookups,
/// coalescing) against the rules; the tests pair it with ground-truth invariants derived from the scripted
/// server's own order, which do not depend on these rules.
struct ReferenceModel {
    /// The sequences: main first once it exists, islands in creation order.
    private var sequences: [ModelSequence] = []
    /// The live end.
    private(set) var liveEnd: RoomLiveEnd = .sealed
    /// `live_gap_seq`.
    private(set) var gapSeq: Int64 = 0
    /// The next identity for a sequence or gap.
    private var nextTag = 1

    /// The model as a shape; empty sequences are left out, as the store's shape query leaves them out.
    var shape: TimelineShape {
        TimelineShape(
            sequences: sequences.filter { !$0.items.isEmpty }.map { sequence in
                ShapeSequence(role: sequence.role, items: sequence.items.map(\.shape))
            })
    }

    /// The model gap at a shape position (the store's shape equals the model's before every operation).
    func gapTag(sequence: Int, index: Int) -> Int? {
        let visible = sequences.filter { !$0.items.isEmpty }
        guard visible.indices.contains(sequence), visible[sequence].items.indices.contains(index),
            case .gap(let gap) = visible[sequence].items[index]
        else {
            return nil
        }
        return gap.tag
    }

    /// A sync timeline at the live end.
    mutating func sync(_ events: [Int], edges: SyncTimelineEdges, prevBatch: Int?, since: Int?) {
        let flagSaysWhole = edges.limited != .limited
        let continuousInEpoch = liveEnd == .continuous(epoch: edges.epoch)
        let streamContinuous = flagSaysWhole && continuousInEpoch && events.count < edges.requestedLimit.count
        var entries = events.map { ModelEntry(event: $0, origin: locate(event: $0) == nil ? .unknown : .known) }
        let mainTag = ensureMain()
        let previousLastIndex = items(of: mainTag).count - 1
        let previousLast = items(of: mainTag).last
        let previousNewest = items(of: mainTag).last { $0.event != nil }?.event
        let holdsNewest = (previousNewest.map(events.contains) ?? false) || events.contains { event in
            locate(event: event).map { sequences[$0.sequence].role == .main } ?? false
        }
        let countBefore = items(of: mainTag).count
        let islands = entries.reduce(into: [Int]()) { tags, entry in
            guard let location = locate(event: entry.event), sequences[location.sequence].role == .island else {
                return
            }
            let tag = sequences[location.sequence].tag
            if !tags.contains(tag) {
                tags.append(tag)
            }
        }
        for tag in islands {
            guard let index = sequenceIndex(tag) else {
                continue
            }
            let moved = sequences[index].items
            sequences.remove(at: index)
            let at = items(of: mainTag).count
            mutateItems(of: mainTag) { $0.append(contentsOf: moved) }
            closeGapBeforeBoundary(in: mainTag, at: at)
        }
        let splicedFirst: ModelItem? = islands.isEmpty ? nil : items(of: mainTag)[countBefore]
        let closed = streamContinuous || holdsNewest
        if !closed {
            let cause: GapCause =
                edges.limited == .limited ? .limitedSync : (events.count >= edges.requestedLimit.count ? .suspectedSkip : .limitedSync)
            let forward = continuousInEpoch ? since : nil
            if case .gap(var gap) = splicedFirst {
                gap.forward = forward ?? gap.forward
                gap.cause = cause
                let updated = gap
                mutateItems(of: mainTag) { $0[countBefore] = .gap(updated) }
            } else if case .boundary = splicedFirst {
            } else if previousLast == nil, events.first == 0, entries.first?.origin == .unknown {
                // A first batch that starts with the room's creation has nothing before it, `prev_batch` or not.
                mutateItems(of: mainTag) { $0.insert(.boundary(.roomStart), at: 0) }
            } else if let prevBatch {
                recordGap(in: mainTag, after: previousLastIndex, backward: prevBatch, forward: forward, cause: cause)
            } else if previousLast?.gapTag != nil || events.isEmpty {
            } else if let forward {
                recordGap(in: mainTag, after: previousLastIndex, backward: nil, forward: forward, cause: cause)
            } else {
                mutateItems(of: mainTag) { $0.insert(.boundary(events.first == 0 ? .roomStart : .visibilityLimit), at: previousLastIndex + 1) }
            }
            gapSeq += 1
        }
        placeRuns(&entries, fallback: .endOf(mainTag))
        closeProvenGaps(entries)
        if let newest = events.last {
            closeTrailingGaps(after: newest)
        }
        coalesce()
        // Position zero is the creation, even when a second sync supplied it before an existing run.
        if events.first == 0, let creation = locate(event: 0), creation.index == 1,
            sequences[creation.sequence].tag == mainTag, items(of: mainTag).first?.gapTag != nil
        {
            mutateItems(of: mainTag) { $0[0] = .boundary(.roomStart) }
        }
        let newestNow = items(of: mainTag).last { $0.event != nil }?.event
        liveEnd = events.isEmpty || newestNow == events.last ? .continuous(epoch: edges.epoch) : .sealed
    }

    /// A `/messages` page into the gap with tag `gapTag`.
    mutating func page(_ events: [Int], gapTag: Int, direction: PaginationDirection, end: Int?, bound: PaginationBound) {
        guard let site = locate(gap: gapTag) else {
            return
        }
        let siteItems = sequences[site.sequence].items
        let neighbour: Int? =
            switch direction {
            case .backward: siteItems.indices.contains(site.index + 1) ? siteItems[site.index + 1].event : nil
            case .forward: siteItems.indices.contains(site.index - 1) ? siteItems[site.index - 1].event : nil
            }
        var entries = events.map { ModelEntry(event: $0, origin: locate(event: $0) == nil ? .unknown : .known) }
        fold(entries, site: ModelSite(gapTag: gapTag, sequenceTag: sequences[site.sequence].tag, direction: direction))
        placeRuns(&entries, fallback: direction == .backward ? .afterGap(gapTag) : .beforeGap(gapTag))
        closeProvenGaps(entries)
        if let neighbour {
            switch direction {
            case .backward:
                if let newest = events.last {
                    closeGaps(between: newest, and: neighbour)
                }
            case .forward:
                if let oldest = events.first {
                    closeGaps(between: neighbour, and: oldest)
                }
            }
        }
        settle(gapTag, events: events, direction: direction, end: end, bound: bound)
        coalesce()
    }

    /// A `/context` result.
    mutating func context(_ events: [Int], start: Int?, end: Int?) {
        guard !events.isEmpty else {
            return
        }
        var entries = events.map { ModelEntry(event: $0, origin: locate(event: $0) == nil ? .unknown : .known) }
        guard entries.contains(where: { $0.origin == .known }) else {
            let older: ModelItem =
                start.map { .gap(ModelGap(tag: newTag(), backward: $0, forward: nil, cause: .islandEdge)) }
                ?? .boundary(events.first == 0 ? .roomStart : .visibilityLimit)
            let newer: [ModelItem] = end.map { [.gap(ModelGap(tag: newTag(), backward: nil, forward: $0, cause: .islandEdge))] } ?? []
            sequences.append(ModelSequence(tag: newTag(), role: .island, items: [older] + events.map(ModelItem.event) + newer))
            return
        }
        fold(entries, site: nil)
        placeRuns(&entries, fallback: .none)
        closeProvenGaps(entries)
        coalesce()
    }

    /// Closes or keeps the site gap after its page.
    private mutating func settle(_ gapTag: Int, events: [Int], direction: PaginationDirection, end: Int?, bound: PaginationBound) {
        guard let site = locate(gap: gapTag), case .gap(var gap) = sequences[site.sequence].items[site.index] else {
            return
        }
        let farSide = events.contains { event in
            guard let location = locate(event: event), location.sequence == site.sequence else {
                return false
            }
            return direction == .backward ? location.index < site.index : location.index > site.index
        }
        let tag = sequences[site.sequence].tag
        switch (farSide, direction, end, bound) {
        case (true, _, _, _):
            mutateItems(of: tag) { $0.remove(at: site.index) }
        case (false, _, .none, .toBounded):
            removeGapsBeside(gapTag, direction: direction)
            if let location = locate(gap: gapTag) {
                mutateItems(of: tag) { $0.remove(at: location.index) }
            }
        case (false, .backward, .some, _) where site.index == 0 && events.first == 0
            && sequences[site.sequence].items.indices.contains(1) && sequences[site.sequence].items[1].event == 0:
            // The page placed the room's creation right after the gap: nothing is older, whatever `end` says.
            mutateItems(of: tag) { $0[site.index] = .boundary(.roomStart) }
        case (false, .backward, .some(let end), _):
            gap.backward = end
            let updated = gap
            mutateItems(of: tag) { $0[site.index] = .gap(updated) }
        case (false, .forward, .some(let end), _):
            gap.forward = end
            let updated = gap
            mutateItems(of: tag) { $0[site.index] = .gap(updated) }
        case (false, .backward, .none, .unbounded):
            removeGapsBeside(gapTag, direction: .backward)
            mutateItems(of: tag) { $0[site.index] = .boundary(site.index == 0 ? .roomStart : .visibilityLimit) }
        case (false, .forward, .none, .unbounded):
            if sequences[site.sequence].role == .main, site.index == sequences[site.sequence].items.count - 1 {
                removeGapsBeside(gapTag, direction: .forward)
                if let location = locate(gap: gapTag) {
                    mutateItems(of: tag) { $0.remove(at: location.index) }
                }
            }
        }
    }

    /// Removes the gaps right beside a gap on the page's side.
    private mutating func removeGapsBeside(_ gapTag: Int, direction: PaginationDirection) {
        while let location = locate(gap: gapTag) {
            let items = sequences[location.sequence].items
            let index = direction == .backward ? location.index + 1 : location.index - 1
            guard items.indices.contains(index), items[index].gapTag != nil else {
                return
            }
            sequences[location.sequence].items.remove(at: index)
        }
    }

    /// Folds every sequence holding a known event of the batch, and the site's sequence, into one.
    private mutating func fold(_ entries: [ModelEntry], site: ModelSite?) {
        let tags = (site.map { [$0.sequenceTag] } ?? []) + entries.compactMap { entry in locate(event: entry.event).map { sequences[$0.sequence].tag } }
        guard let target = tags.first(where: { tag in sequenceIndex(tag).map { sequences[$0].role == .main } ?? false }) ?? tags.first else {
            return
        }
        var folded = [target]
        for tag in tags where !folded.contains(tag) {
            folded.append(tag)
            guard let index = foldIndex(of: tag, into: target, entries: entries, site: site), let source = sequenceIndex(tag) else {
                continue
            }
            let moved = sequences[source].items
            sequences.remove(at: source)
            mutateItems(of: target) { $0.insert(contentsOf: moved, at: index) }
            closeGapBeforeBoundary(in: target, at: index)
        }
    }

    /// Removes the gap right before a folded block that starts with a boundary.
    private mutating func closeGapBeforeBoundary(in tag: Int, at index: Int) {
        let current = items(of: tag)
        guard index > 0, current.indices.contains(index), case .boundary = current[index], current[index - 1].gapTag != nil else {
            return
        }
        mutateItems(of: tag) { $0.remove(at: index - 1) }
    }

    /// The item index in `target` where the block of sequence `tag` goes.
    private func foldIndex(of tag: Int, into target: Int, entries: [ModelEntry], site: ModelSite?) -> Int? {
        let own = entries.indices.filter { locate(event: entries[$0].event).map { sequences[$0.sequence].tag == tag } ?? false }
        let anchors = entries.indices.filter { locate(event: entries[$0].event).map { sequences[$0.sequence].tag == target } ?? false }
        let older = own.first.flatMap { first in anchors.last { $0 < first } }
        let newer = own.last.flatMap { last in anchors.first { $0 > last } }
        if !own.isEmpty, let older, let location = locate(event: entries[older].event) {
            return location.index + 1
        }
        if !own.isEmpty, let newer, let location = locate(event: entries[newer].event) {
            return location.index
        }
        switch (own.isEmpty, site) {
        case (true, .some(let site)):
            let edge = site.direction == .backward ? anchors.last : anchors.first
            guard let edge, let location = locate(event: entries[edge].event) else {
                return nil
            }
            return site.direction == .backward ? location.index + 1 : location.index
        case (false, .some(let site)):
            guard let gap = locate(gap: site.gapTag), sequences[gap.sequence].tag == target else {
                return nil
            }
            return site.direction == .backward ? gap.index + 1 : gap.index
        case (false, .none):
            guard let edge = anchors.last, let location = locate(event: entries[edge].event) else {
                return nil
            }
            return location.index + 1
        case (true, .none):
            return nil
        }
    }

    /// Places each run of unknown entries next to its known neighbour, or at the fallback.
    private mutating func placeRuns(_ entries: inout [ModelEntry], fallback: ModelFallback) {
        let runs = entries.indices.reduce(into: [Range<Int>]()) { runs, index in
            guard entries[index].origin == .unknown else {
                return
            }
            if let last = runs.last, last.upperBound == index {
                runs[runs.count - 1] = last.lowerBound..<(index + 1)
            } else {
                runs.append(index..<(index + 1))
            }
        }
        for (runIndex, run) in runs.enumerated() {
            let events = run.map { ModelItem.event(entries[$0].event) }
            if run.upperBound < entries.count, let location = locate(event: entries[run.upperBound].event) {
                insert(events, at: location)
            } else if run.lowerBound > 0, let location = locate(event: entries[run.lowerBound - 1].event) {
                insert(events, at: ModelLocation(sequence: location.sequence, index: location.index + 1))
            } else {
                switch fallback {
                case .endOf(let tag):
                    mutateItems(of: tag) { $0.append(contentsOf: events) }
                case .afterGap(let gap):
                    if let location = locate(gap: gap) {
                        insert(events, at: ModelLocation(sequence: location.sequence, index: location.index + 1))
                    }
                case .beforeGap(let gap):
                    if let location = locate(gap: gap) {
                        insert(events, at: location)
                    }
                case .none:
                    break
                }
            }
            for index in run {
                entries[index].origin = .run(runIndex)
            }
        }
    }

    /// Deletes the gaps between consecutive entries not placed by one run.
    private mutating func closeProvenGaps(_ entries: [ModelEntry]) {
        for (older, newer) in zip(entries, entries.dropFirst()) {
            if case .run(let olderRun) = older.origin, case .run(let newerRun) = newer.origin, olderRun == newerRun {
                continue
            }
            closeGaps(between: older.event, and: newer.event)
        }
    }

    /// Deletes the items between two events of one sequence when all of them are gaps.
    private mutating func closeGaps(between older: Int, and newer: Int) {
        guard let low = locate(event: older), let high = locate(event: newer), low.sequence == high.sequence, low.index < high.index else {
            return
        }
        let between = sequences[low.sequence].items[(low.index + 1)..<high.index]
        guard between.allSatisfy({ $0.gapTag != nil }) else {
            return
        }
        sequences[low.sequence].items.removeSubrange((low.index + 1)..<high.index)
    }

    /// Deletes the items after an event when all of them are gaps.
    private mutating func closeTrailingGaps(after event: Int) {
        guard let location = locate(event: event) else {
            return
        }
        let after = sequences[location.sequence].items[(location.index + 1)...]
        if after.allSatisfy({ $0.gapTag != nil }) {
            sequences[location.sequence].items.removeSubrange((location.index + 1)...)
        }
    }

    /// Merges adjacent gaps: the older survives, with the older side's forward and the newer side's backward
    /// token and the newer cause.
    private mutating func coalesce() {
        for sequence in sequences.indices {
            var index = 0
            while index + 1 < sequences[sequence].items.count {
                if case .gap(let older) = sequences[sequence].items[index], case .gap(let newer) = sequences[sequence].items[index + 1] {
                    sequences[sequence].items[index] = .gap(
                        ModelGap(tag: older.tag, backward: newer.backward ?? older.backward, forward: older.forward ?? newer.forward, cause: newer.cause))
                    sequences[sequence].items.remove(at: index + 1)
                } else {
                    index += 1
                }
            }
        }
    }

    /// Records a gap after `index` of a sequence, merging into a gap beside it.
    private mutating func recordGap(in tag: Int, after index: Int, backward: Int?, forward: Int?, cause: GapCause) {
        let current = items(of: tag)
        if index >= 0, case .gap(var gap) = current[index] {
            gap.backward = backward ?? gap.backward
            gap.cause = cause
            let updated = gap
            mutateItems(of: tag) { $0[index] = .gap(updated) }
        } else if current.indices.contains(index + 1), case .gap(var gap) = current[index + 1] {
            gap.forward = forward ?? gap.forward
            gap.cause = cause
            let updated = gap
            mutateItems(of: tag) { $0[index + 1] = .gap(updated) }
        } else {
            let gap = ModelGap(tag: newTag(), backward: backward, forward: forward, cause: cause)
            mutateItems(of: tag) { $0.insert(.gap(gap), at: index + 1) }
        }
    }

    /// The main sequence's tag, creating main first in the list.
    private mutating func ensureMain() -> Int {
        if let main = sequences.first(where: { $0.role == .main }) {
            return main.tag
        }
        let tag = newTag()
        sequences.insert(ModelSequence(tag: tag, role: .main, items: []), at: 0)
        return tag
    }

    /// Inserts items at a location.
    private mutating func insert(_ items: [ModelItem], at location: ModelLocation) {
        sequences[location.sequence].items.insert(contentsOf: items, at: location.index)
    }

    /// The items of a sequence.
    private func items(of tag: Int) -> [ModelItem] {
        sequenceIndex(tag).map { sequences[$0].items } ?? []
    }

    /// Changes the items of a sequence.
    private mutating func mutateItems(of tag: Int, _ change: (inout [ModelItem]) -> Void) {
        guard let index = sequenceIndex(tag) else {
            return
        }
        change(&sequences[index].items)
    }

    /// The array index of a sequence.
    private func sequenceIndex(_ tag: Int) -> Int? {
        sequences.firstIndex { $0.tag == tag }
    }

    /// Where an event is.
    private func locate(event: Int) -> ModelLocation? {
        for (sequence, value) in sequences.enumerated() {
            if let index = value.items.firstIndex(of: .event(event)) {
                return ModelLocation(sequence: sequence, index: index)
            }
        }
        return nil
    }

    /// Where a gap is.
    private func locate(gap tag: Int) -> ModelLocation? {
        for (sequence, value) in sequences.enumerated() {
            if let index = value.items.firstIndex(where: { $0.gapTag == tag }) {
                return ModelLocation(sequence: sequence, index: index)
            }
        }
        return nil
    }

    /// A fresh identity.
    private mutating func newTag() -> Int {
        defer { nextTag += 1 }
        return nextTag
    }
}

/// A model sequence.
private struct ModelSequence {
    /// Its identity.
    let tag: Int
    /// Main or island.
    let role: SequenceRole
    /// Its items.
    var items: [ModelItem]
}

/// A model item.
private enum ModelItem: Equatable {
    /// An event by server position.
    case event(Int)
    /// A gap.
    case gap(ModelGap)
    /// A boundary.
    case boundary(TimelineBoundary)

    /// The event's position.
    var event: Int? {
        if case .event(let index) = self { index } else { nil }
    }

    /// The gap's identity.
    var gapTag: Int? {
        if case .gap(let gap) = self { gap.tag } else { nil }
    }

    /// The item as a shape item.
    var shape: ShapeItem {
        switch self {
        case .event(let index): .event(index)
        case .gap(let gap): .gap(ShapeGap(backward: gap.backward, forward: gap.forward, cause: gap.cause))
        case .boundary(let boundary): .boundary(boundary)
        }
    }
}

/// A model gap.
private struct ModelGap: Equatable {
    /// Its identity.
    let tag: Int
    /// The backward token's position.
    var backward: Int?
    /// The forward token's position.
    var forward: Int?
    /// The cause.
    var cause: GapCause
}

/// An event of a batch in the model.
private struct ModelEntry {
    /// Its server position.
    let event: Int
    /// Placed before the merge, or by which run.
    var origin: ModelOrigin
}

/// Where a model entry's slot came from.
private enum ModelOrigin: Equatable {
    /// Not placed yet.
    case unknown
    /// Placed before the merge.
    case known
    /// Placed by this run.
    case run(Int)
}

/// A position in the model.
private struct ModelLocation {
    /// The array index of the sequence.
    let sequence: Int
    /// The item index.
    let index: Int
}

/// The gap site of a page in the model.
private struct ModelSite {
    /// The site gap.
    let gapTag: Int
    /// Its sequence.
    let sequenceTag: Int
    /// The page's direction.
    let direction: PaginationDirection
}

/// Where a batch without known events goes in the model.
private enum ModelFallback {
    /// The end of a sequence.
    case endOf(Int)
    /// Right after a gap.
    case afterGap(Int)
    /// Right before a gap.
    case beforeGap(Int)
    /// Nowhere.
    case none
}
