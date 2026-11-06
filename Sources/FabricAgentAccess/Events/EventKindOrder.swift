/// The catalog's checks of the event kinds and the order the hub tries them in (agent access 8.3, 5.8).
///
/// Adding a kind is purely additive: two kinds whose arrival filters overlap (a shared source, a shared type and
/// discriminators that are not disjoint) are refused unless one refines the other, directly or through others, since
/// the order of trying would otherwise silently move arrivals away from an existing kind's waiters. The kinds are then
/// tried most refined first, so a refining kind claims an arrival before the kind it refines; the first kind that
/// derives a payload claims the arrival, and no other order matters.
enum EventKindOrder {
    /// `kinds` checked and in the order the hub tries them.
    static func checked(_ kinds: [AnyEventKind]) throws(CatalogFailure) -> [AnyEventKind] {
        var byName: [EventKindName: AnyEventKind] = [:]
        for kind in kinds {
            guard kind.name.isValid else {
                throw .invalidEventKindName(kind.name)
            }
            guard byName[kind.name] == nil else {
                throw .duplicateEventKind(kind.name)
            }
            byName[kind.name] = kind
        }
        var depth: [EventKindName: Int] = [:]
        for kind in kinds {
            depth[kind.name] = try refinementDepth(of: kind, in: byName)
        }
        for (index, kind) in kinds.enumerated() {
            for other in kinds[(index + 1)...] where kind.arrivals.overlaps(other.arrivals) {
                guard refines(kind.name, other.name, in: byName) || refines(other.name, kind.name, in: byName) else {
                    throw .eventKindsOverlap(min(kind.name, other.name), max(kind.name, other.name))
                }
            }
        }
        return kinds.sorted { lhs, rhs in
            let left = depth[lhs.name] ?? 0
            let right = depth[rhs.name] ?? 0
            return left != right ? left > right : lhs.name < rhs.name
        }
    }

    /// How many refinements lie between `kind` and a kind that refines nothing; a refined name the catalog does not
    /// register, or a cycle, is refused.
    private static func refinementDepth(of kind: AnyEventKind, in byName: [EventKindName: AnyEventKind]) throws(CatalogFailure) -> Int {
        var depth = 0
        var seen: Set<EventKindName> = [kind.name]
        var current = kind
        while let refined = current.refines {
            guard let next = byName[refined] else {
                throw .unknownEventKind(refined)
            }
            guard seen.insert(refined).inserted else {
                throw .refinementCycle(kind.name)
            }
            depth &+= 1
            current = next
        }
        return depth
    }

    /// Whether `narrow` refines `broad`, directly or through other kinds.
    private static func refines(_ narrow: EventKindName, _ broad: EventKindName, in byName: [EventKindName: AnyEventKind]) -> Bool {
        var current = byName[narrow]?.refines
        var steps = 0
        while let name = current, steps <= byName.count {
            if name == broad {
                return true
            }
            current = byName[name]?.refines
            steps &+= 1
        }
        return false
    }
}
