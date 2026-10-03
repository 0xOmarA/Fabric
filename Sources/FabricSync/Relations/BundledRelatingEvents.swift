package import FabricJSON
package import FabricProtocol

/// The relating events a served event carries in its bundled aggregations, to be stored like any other
/// event (DC 8.9, relations modes 10 and 12).
///
/// Bundles are hints: the latest edit (`m.replace`) and the thread's latest reply (`m.thread.latest_event`)
/// are full events, so the ingest stores them with the container's room ID and they enter the same
/// decryption and relation paths as events from sync. Nothing else of a bundle feeds the relations index
/// except `m.thread.count`, which `ThreadSummaryFormula` reads from the root's stored bytes as an
/// approximate count; reference chunks name only IDs and annotation counts are never bundled by the spec
/// (and ignored when a server sends them). The ingest stores each event if absent and passes it to
/// `RedactionCascade.settle`, so a bundled copy never resurrects an event Fabric has seen redacted.
///
/// ```swift
/// for relating in BundledRelatingEvents.of(event).events { try store(relating) }
/// ```
package struct BundledRelatingEvents: Sendable {
    /// How deep bundles inside bundled events are followed: the latest reply's own latest edit is one
    /// level down (MSC3856, as tuwunel serves it).
    static let depth = 2

    /// The relating events, each decoded with the container's room.
    package let events: [Decoded<TimelineEvent>]

    /// The relating events bundled in `event` and, one level down, in those events.
    package static func of(_ event: TimelineEvent) -> BundledRelatingEvents {
        BundledRelatingEvents(events: collect(from: event, depth: depth))
    }

    /// The bundled events of `event`, following valid ones down to `depth` levels.
    private static func collect(from event: TimelineEvent, depth: Int) -> [Decoded<TimelineEvent>] {
        guard depth > 0, case .present(let unsigned) = event.unsigned, case .present(let bundle) = unsigned.relations
        else {
            return []
        }
        let raws = [bundle.latestEdit.value, bundle.thread.value?.latestEvent].compactMap(\.self)
        return raws.flatMap { raw -> [Decoded<TimelineEvent>] in
            guard let document = try? raw.document() else {
                return []
            }
            let decoded = TimelineEvent.decode(document.root, room: .container(event.room))
            guard case .valid(let relating, _) = decoded else {
                return [decoded]
            }
            return [decoded] + collect(from: relating, depth: depth - 1)
        }
    }
}
