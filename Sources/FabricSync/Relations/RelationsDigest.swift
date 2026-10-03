internal import FabricCore
internal import FabricStore

/// How the rows of the relations index enter a `ProjectionDigest` (BB-A9): each section starts with its
/// name and row count, and every column, present or absent, adds a tagged value, so two different row
/// sets can never hash alike.
enum RelationsDigest {
    /// Adds relation rows.
    static func add(_ rows: [RelationRowValue], into digester: inout ProjectionDigester) {
        section("event_relation", count: rows.count, into: &digester)
        for row in rows {
            digester.add(row.relating.value)
            digester.add(row.room.value)
            add(row.target, into: &digester)
            digester.add(row.kind.code.rawValue)
            digester.add(row.rawType)
            digester.add(row.sender.value)
            add(row.kind.sentKey, into: &digester)
            add(row.kind.normalizedKey, into: &digester)
            digester.add(row.validity.code.rawValue)
            add(row.validity.reason?.rawValue, into: &digester)
            digester.add(row.orderTimestamp)
        }
    }

    /// Adds thread assignments.
    static func add(_ rows: [StoredAssignment], into digester: inout ProjectionDigester) {
        section("event_thread", count: rows.count, into: &digester)
        for row in rows {
            digester.add(row.event.value)
            switch row.assignment {
            case .main:
                digester.add(ThreadAssignmentKind.main.rawValue)
            case .thread(let root):
                digester.add(ThreadAssignmentKind.thread.rawValue)
                add(root, into: &digester)
            case .unresolved(let waitsOn):
                digester.add(ThreadAssignmentKind.unresolved.rawValue)
                add(waitsOn, into: &digester)
            }
        }
    }

    /// Adds effective content pointers.
    static func add(_ rows: [EffectiveContentValue], into digester: inout ProjectionDigester) {
        section("event_effective", count: rows.count, into: &digester)
        for row in rows {
            digester.add(row.event.value)
            add(row.edit?.value, into: &digester)
            add(row.pendingEdit?.rawValue, into: &digester)
            digester.add(row.editCount)
            digester.add(row.contentVersion)
        }
    }

    /// Adds reaction aggregates.
    static func add(_ rows: [ReactionAggregateValue], into digester: inout ProjectionDigester) {
        section("reaction_aggregate", count: rows.count, into: &digester)
        for row in rows {
            digester.add(row.target.value)
            digester.add(row.key.bytes)
            digester.add(row.count)
            add(row.ownRelating?.value, into: &digester)
            add(row.ownOutgoing?.rawValue, into: &digester)
            digester.add(row.firstOrder)
        }
    }

    /// Adds thread summaries.
    static func add(_ rows: [ThreadSummaryValue], into digester: inout ProjectionDigester) {
        section("thread_summary", count: rows.count, into: &digester)
        for row in rows {
            digester.add(row.root.value)
            digester.add(row.room.value)
            digester.add(row.replyCount)
            add(row.serverCount, into: &digester)
            digester.add(row.latest.value)
            digester.add(row.participation.rawValue)
            digester.add(row.activityCommit)
        }
    }

    /// Starts a section.
    private static func section(_ name: String, count: Int, into digester: inout ProjectionDigester) {
        digester.add(name)
        digester.add(Int64(count))
    }

    /// Adds a target: an integer, or a tagged event ID that no stored row can match.
    private static func add(_ target: RelationTargetKey, into digester: inout ProjectionDigester) {
        switch target {
        case .interned(let nid):
            digester.add(nid.value)
        case .notInterned(let id):
            digester.add("not interned")
            digester.add(id.rawValue)
        }
    }

    /// Adds an integer column whose absence is certain.
    private static func add(_ value: Int64?, into digester: inout ProjectionDigester) {
        switch value {
        case .some(let value):
            digester.add("present")
            digester.add(value)
        case .none:
            digester.add("absent")
        }
    }

    /// Adds a text column whose absence is certain.
    private static func add(_ value: String?, into digester: inout ProjectionDigester) {
        switch value {
        case .some(let value):
            digester.add("present")
            digester.add(value)
        case .none:
            digester.add("absent")
        }
    }
}
