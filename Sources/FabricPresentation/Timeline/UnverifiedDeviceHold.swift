package import FabricCore
internal import FabricSync

/// Messages from devices their senders have not cross-signed, kept out of sight until the user asks for them
/// (`end_to_end_encryption.md` lines 68 to 71: such messages "cannot be trusted and SHOULD NOT be displayed to the user";
/// owner decision 16, answer 5).
///
/// A message, media, location or poll whose header reads `collapsedUnverifiedDevice` becomes a
/// `fromUnverifiedDevice` row that names the sender and offers Show Message, unless the user showed that event. The
/// authenticity is read at every read (EI 1.23), so a device its owner cross-signs later shows its messages on the
/// next frame without being shown by hand. Showing is never remembered beyond the timeline that showed it.
///
/// ```swift
/// let rows = UnverifiedDeviceHold.collapsed(model.rows, shown: model.shownFromUnverifiedDevices)
/// ```
nonisolated package enum UnverifiedDeviceHold {
    /// `rows` with every row from a device its sender has not cross-signed collapsed, except the events in `shown`.
    package static func collapsed(_ rows: [TimelineItem], shown: Set<EventId>) -> [TimelineItem] {
        rows.map { collapsed($0, shown: shown) }
    }

    /// `item` collapsed when it is content from a device its sender has not cross-signed and not in `shown`; else as it is.
    package static func collapsed(_ item: TimelineItem, shown: Set<EventId>) -> TimelineItem {
        guard let header = heldHeader(of: item.content) else {
            return item
        }
        if case .item(.event(let event)) = item.id, shown.contains(event) {
            return item
        }
        return TimelineItem(id: item.id, content: .fromUnverifiedDevice(header), placement: item.placement)
    }

    /// The header of content the sender wrote that came from a device they have not cross-signed; nil for anything else.
    /// Calls and verification requests stay: they lead to the flows that establish trust, and say nothing the sender wrote.
    package static func heldHeader(of content: TimelineItemContent) -> EventHeader? {
        let header: EventHeader
        switch content {
        case .message(let item): header = item.header
        case .media(let item): header = item.header
        case .location(let item): header = item.header
        case .poll(let item): header = item.header
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .awaitingDecryption, .undecryptable, .unsupported, .gap, .windowEdge,
            .boundary, .daySeparator, .readMarker, .outgoing, .fromUnverifiedDevice:
            return nil
        }
        return header.disclosure == .collapsedUnverifiedDevice ? header : nil
    }
}
