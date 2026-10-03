import FabricStore

/// Invariants of a stored order that follow from the scripted server's own event order alone, independent of
/// the merge rules: the third-party-like half of the timeline property tests.
enum GroundTruth {
    /// Every way `shape` contradicts the server order: an event stored twice, events out of server order, two
    /// events shown adjacent with server events missing between them (the C44 hole), adjacent gaps, a gap
    /// whose tokens cannot fetch the events it hides, a boundary not at the start of reachable history.
    static func violations(of shape: TimelineShape) -> [String] {
        var found: [String] = []
        let events = shape.sequences.flatMap { $0.items.compactMap(\.event) }
        if Set(events).count != events.count {
            found.append("an event is stored twice")
        }
        for sequence in shape.sequences {
            found += violations(in: sequence.items)
        }
        return found
    }

    /// The violations inside one sequence.
    private static func violations(in items: [ShapeItem]) -> [String] {
        var found: [String] = []
        let events = items.compactMap(\.event)
        if zip(events, events.dropFirst()).contains(where: { $0 >= $1 }) {
            found.append("events out of server order")
        }
        for (older, newer) in zip(items, items.dropFirst()) {
            switch (older, newer) {
            case (.event(let low), .event(let high)) where high != low + 1:
                found.append("e\(low) and e\(high) shown adjacent with events between them")
            case (.gap, .gap):
                found.append("adjacent gaps")
            case (.event, .event), (.event, .gap), (.event, .boundary), (.gap, .event), (.gap, .boundary), (.boundary, _):
                break
            }
        }
        for (index, item) in items.enumerated() {
            switch item {
            case .gap(let gap):
                let before = items[..<index].last { $0.event != nil }?.event
                let after = items[(index + 1)...].first { $0.event != nil }?.event
                if let backward = gap.backward, let after, backward < after {
                    found.append("gap before e\(after) has backward token t\(backward), which skips events")
                }
                if let forward = gap.forward, let before, forward > before + 1 {
                    found.append("gap after e\(before) has forward token t\(forward), which skips events")
                }
                if gap.backward == nil, gap.forward == nil {
                    found.append("gap without tokens")
                }
            case .boundary(.roomStart):
                if index != 0 || (items.count > 1 && items[1] != .event(0)) {
                    found.append("roomStart not at the room's start")
                }
            case .boundary(.visibilityLimit):
                found.append("visibilityLimit in a room whose history is all visible")
            case .event:
                break
            }
        }
        return found
    }
}
