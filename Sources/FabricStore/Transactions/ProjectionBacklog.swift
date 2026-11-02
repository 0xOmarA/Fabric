/// The marks each projection stage has not taken yet in one write transaction (DC 4.1, backbone 2.3).
///
/// The projections of one stage always run together, over the marks selected when the stage begins and through the
/// same scope filter, so they consume the same marks of their inputs: one backlog per stage is enough, where a consumed
/// set per projection would have to be compared with the transaction's marks on every run. A stage's backlog lists
/// only the partitions (rooms, or everything outside rooms) it has taken from; until it takes from a partition, every
/// mark the transaction holds there is pending and is read from the dirty set itself when the stage takes it, sharing
/// its scope sets. A room's run therefore costs its own partition: a first run takes the room's marks without copying
/// them, a later run (the next part of an oversized room) takes what the room added since, and neither depends on how
/// many marks the transaction already holds. Only marks recorded in a partition the stage already took from (in every
/// partition, once a run took everything) are kept a second time.
struct ProjectionBacklog {
    /// The stages whose projections read each kind; a kind no projection reads joins no backlog.
    private let readers: [InputKind: [ProjectionStage]]
    /// The kinds each stage's projections read.
    private let inputs: [ProjectionStage: Set<InputKind>]
    /// The backlog of each stage that has taken marks; a stage without an entry has taken nothing yet.
    private var stages: [ProjectionStage: StageBacklog] = [:]
    /// The transaction's tally, where listing and dropping a mark count one visit per stage. Taking and restoring
    /// count into the tally of the sets they read, the transaction's dirty set and the sets built from it.
    private let counting: VisitCounting

    /// An empty backlog for the projections of `registry`, counting its work into `counting`.
    init(_ registry: ProjectionRegistry, counting: VisitCounting) {
        readers = registry.stagesReading
        inputs = registry.stageInputs
        self.counting = counting
    }

    /// Lists a mark new to the transaction for every stage that reads its kind and has taken from its partition.
    mutating func add(_ mark: DirtyMark) {
        for stage in readers[mark.kind] ?? [] {
            stages[stage]?.add(mark)
            counting.add(1)
        }
    }

    /// Takes a mark that a savepoint rollback removes from the transaction out of every backlog.
    mutating func remove(_ mark: DirtyMark) {
        for stage in readers[mark.kind] ?? [] {
            stages[stage]?.remove(mark)
            counting.add(1)
        }
    }

    /// Removes and returns the marks of `stage` whose scopes pass `filter`; the partitions the stage has not taken from
    /// yet are read from `dirty`, the transaction's marks, whose tally the taken set carries and counts its walk in.
    mutating func take(_ stage: ProjectionStage, _ filter: ScopeFilter, from dirty: DirtySet) -> DirtySet {
        var backlog = stages.removeValue(forKey: stage) ?? StageBacklog()
        let kinds = inputs[stage] ?? []
        let taken: DirtySet
        switch filter {
        case .everything: taken = backlog.takeAll(from: dirty, kinds: kinds)
        case .room(let room): taken = backlog.take(.inside(room), from: dirty, kinds: kinds)
        case .outsideRooms: taken = backlog.take(.outsideRooms, from: dirty, kinds: kinds)
        }
        stages[stage] = backlog
        return taken
    }

    /// Gives marks that `stage` took back to its backlog, when the run that took them failed or the savepoint it ran
    /// in rolls back, so a later run of the stage applies them again; the walk counts into the marks' tally.
    mutating func restore(_ marks: DirtySet, to stage: ProjectionStage) {
        stages[stage, default: StageBacklog()].restore(marks)
    }
}

/// One stage's untaken marks: listed for the partitions it took from, and either every mark or none of the others.
private struct StageBacklog {
    /// The untaken marks of each partition the stage took from; an entry with no marks still says the partition was
    /// taken, so marks recorded there later are listed.
    private var listed: [ScopeRoom: [InputKind: Set<DirtyScope>]] = [:]
    /// What is pending in the partitions without an entry.
    private var unlisted = UnlistedPartitions.everyMarkPending

    /// Lists `mark` when its partition has an entry, or when no unlisted partition is read from the dirty set any more.
    mutating func add(_ mark: DirtyMark) {
        let room = mark.scope.room
        switch unlisted {
        case .everyMarkPending:
            listed[room]?[mark.kind, default: []].insert(mark.scope)
        case .nothingPending:
            listed[room, default: [:]][mark.kind, default: []].insert(mark.scope)
        }
    }

    /// Drops `mark` from its partition's list; an unlisted partition is read from the dirty set, which drops it too.
    mutating func remove(_ mark: DirtyMark) {
        let room = mark.scope.room
        listed[room]?[mark.kind]?.remove(mark.scope)
        if listed[room]?[mark.kind]?.isEmpty == true {
            listed[room]?[mark.kind] = nil
        }
    }

    /// Takes one partition: its listed marks, or the dirty set's marks of `kinds` there when it has no entry and its
    /// marks are all pending. The partition keeps an empty entry, so marks recorded there later are listed.
    mutating func take(_ room: ScopeRoom, from dirty: DirtySet, kinds: Set<InputKind>) -> DirtySet {
        let pending: [InputKind: Set<DirtyScope>]
        if let marks = listed.updateValue([:], forKey: room) {
            pending = marks
        } else {
            switch unlisted {
            case .everyMarkPending: pending = dirty.marks(in: room, of: kinds)
            case .nothingPending: pending = [:]
            }
        }
        return DirtySet(partition: room, pending, counting: dirty.counting)
    }

    /// Takes every pending mark. Nothing is pending afterwards, so the partitions are unlisted and every later mark is
    /// listed. A stage that never took a partition hands over the dirty set's marks of `kinds` without walking them.
    mutating func takeAll(from dirty: DirtySet, kinds: Set<InputKind>) -> DirtySet {
        let listedNow = listed
        listed = [:]
        let mode = unlisted
        unlisted = .nothingPending
        switch mode {
        case .everyMarkPending where listedNow.isEmpty:
            return dirty.restricted(to: kinds, .everything)
        case .everyMarkPending:
            var taken = DirtySet(counting: dirty.counting)
            for room in dirty.rooms {
                taken.formUnion(
                    DirtySet(partition: room, listedNow[room] ?? dirty.marks(in: room, of: kinds), counting: dirty.counting))
            }
            return taken
        case .nothingPending:
            var taken = DirtySet(counting: dirty.counting)
            for (room, marks) in listedNow {
                taken.formUnion(DirtySet(partition: room, marks, counting: dirty.counting))
            }
            return taken
        }
    }

    /// Lists taken marks again. They were listed or read from the dirty set when taken, and the take gave their
    /// partition an entry (or unlisted every partition with nothing pending), so listing them restores the backlog;
    /// each scope listed again counts one visit in the marks' tally.
    mutating func restore(_ marks: DirtySet) {
        var handled = 0
        for room in marks.rooms {
            for (kind, scopes) in marks.marks(in: room) {
                listed[room, default: [:]][kind, default: []].formUnion(scopes)
                handled &+= scopes.count
            }
        }
        marks.counting.add(handled)
    }
}

/// What a stage has pending in the partitions its backlog does not list.
private enum UnlistedPartitions {
    /// The stage has never taken all marks: an unlisted partition's marks of the stage's kinds are all pending.
    case everyMarkPending
    /// A run took every mark: an unlisted partition has nothing pending, and every later mark is listed.
    case nothingPending
}
