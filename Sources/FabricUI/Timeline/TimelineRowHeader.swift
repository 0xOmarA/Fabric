package import FabricCore
package import FabricPresentation
internal import FabricSync

/// Facts about timeline rows that several parts of the timeline read: a row's event header, its event, and who sent
/// it as the attention facts count it.
nonisolated package enum TimelineRowHeader {
    /// The event header of a row that shows one stored event; nil for gaps, separators, the read marker, collapsed
    /// runs and echoes.
    package static func header(of content: TimelineItemContent) -> EventHeader? {
        switch content {
        case .message(let item): item.header
        case .media(let item): item.header
        case .location(let item): item.header
        case .call(let item): item.header
        case .poll(let item): item.header
        case .stateChange(let item): item.header
        case .verificationRequest(let header, _), .redacted(let header), .awaitingDecryption(let header), .undecryptable(let header, _),
            .unsupported(let header, _), .fromUnverifiedDevice(let header):
            header
        case .collapsedRun, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing: nil
        }
    }

    /// The fact the attention publisher reports for a visible row: its event in `room`, the instant it became at
    /// least half visible, and whether the user sent it; nil for rows that show no stored event.
    package static func visibleFact(of item: TimelineItem, in room: RoomId, since instant: ContinuousClock.Instant) -> VisibleRowFact? {
        guard let header = header(of: item.content) else {
            return nil
        }
        let authorship: FabricCore.Authorship =
            switch header.authorship {
            case .own: .ownEvent
            case .others: .otherUser
            }
        return VisibleRowFact(event: EventKey(room: room, event: header.event), visibleSince: instant, authorship: authorship)
    }
}
