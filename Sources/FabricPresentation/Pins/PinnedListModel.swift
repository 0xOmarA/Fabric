package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import Observation

/// The pinned messages of a room as the header's Pins tab lists them (DESIGN.md 3.7.3, 3.13.7; DC 9.11;
/// `m.room.pinned_events.yaml`): the room's current `m.room.pinned_events` list in the event's order, each pin as a
/// timeline row shows its event, rebuilt through the per-frame pipeline whenever the list, a pinned event, its
/// decryption, its redaction, the senders' names or the room's power levels change, so a pin made or removed by anyone,
/// on any device, shows without a reload.
///
/// Only displayable pins are listed (`PinnedEventsReading`'s one classification, which the server-notices banner shares):
/// an event the server refused or does not have (403, 404), a redacted event, a state event, and in the server-notices
/// room an active notice are left out; a pin that cannot be decrypted yet is listed as the transcript shows such a
/// message. A pin the store lacks is resolving until the account's event loader (`EventFetching`, the look-up a
/// quoted reply's target and a thread's missing root take, `GET /rooms/{roomId}/event/{eventId}`) stored it or
/// remembered that the server will not give it; the fetch's commit reads the list again. The fetches run in
/// `MissingEventFetches`, which tries one that could not be answered again at the best-effort backoff, so a pin is never
/// left resolving for good and never asked for in a flood.
///
/// Reading the list sends nothing another person can see: it reads the store and fetches events by ID.
///
/// ```swift
/// let pins = PinnedListModel(room: room, own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter,
///     events: surface.events)
/// header.pinCount = pins.content.output?.count
/// ```
package final class PinnedListModel: Observable {
    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<PinnedListDefinition>
    /// The fetches of the pins the store lacks.
    private let fetches: MissingEventFetches
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// What the list shows.
    private var stored: PinnedListContent = .loading

    /// The pins of `room`, read through `reader` as `own`'s account sees them, fetching the ones the store lacks
    /// through `events`, waiting between a failed fetch's tries on `clock`.
    package init(
        room: RoomId, own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        events: any EventFetching, clock: any Clock<Duration>
    ) {
        self.room = room
        fetches = MissingEventFetches(events: events, clock: clock, census: feed.census)
        query = LiveQuery(
            definition: PinnedListDefinition(own: own), parameters: PinnedListParameters(room: room, formatter: formatter), reader: reader, feed: feed,
            scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// What the list shows.
    package var content: PinnedListContent {
        registrar.access(self, keyPath: \.content)
        return stored
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        fetches.runningTasks + query.runningTasks
    }

    /// The store version the shown list was read at (tests wait for the read a commit asked for).
    package var shownVersion: ShownVersion {
        query.shownVersion
    }

    /// Reads the list again (the tab's Try Again after a failed read).
    package func refresh() {
        query.refresh()
    }

    /// Takes one application.
    private func applied(_ application: QueryApplication<PinnedListOutput>) {
        let next: PinnedListContent =
            switch (application, stored) {
            case (.output(let output, _), _): .loaded(output)
            case (.failure(let failure), .loaded(let output)), (.failure(let failure), .failedKeeping(let output, _)):
                .failedKeeping(output, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            stored = next
        }
        if case .loaded(let output) = next {
            fetchMissing(output.pins)
        }
    }

    /// Hands the resolving pins to the fetches, which start what is new and stop what is no longer listed.
    private func fetchMissing(_ pins: [PinnedListItem]) {
        fetches.want(
            Set(pins.compactMap { pin in
                if case .resolving(let event) = pin { PinnedEventReference(room: room, event: event) } else { nil }
            }))
    }

    /// How many fetches of missing pins were asked of the loader, retries included (tests).
    package var fetchesAsked: Int {
        fetches.asked
    }
}

/// What the Pins tab shows.
package enum PinnedListContent {
    /// The first read has not finished.
    case loading
    /// The pins.
    case loaded(PinnedListOutput)
    /// The last read failed; the pins before stay shown.
    case failedKeeping(PinnedListOutput, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)

    /// The pins shown, once a read finished.
    package var output: PinnedListOutput? {
        switch self {
        case .loaded(let output), .failedKeeping(let output, _): output
        case .loading, .failed: nil
        }
    }
}

/// One read of a room's pinned list.
nonisolated package struct PinnedListOutput: Sendable, Equatable {
    /// The listed pins in the event's order: the ones shown and the ones still resolving.
    package let pins: [PinnedListItem]
    /// Whether the account may change the room's pinned list (DC 9.7: its power reaches the level of
    /// `m.room.pinned_events`, and it is joined): Unpin and the empty state's wording follow it.
    package let mayEditPins: Bool

    /// A list from its parts.
    package init(pins: [PinnedListItem], mayEditPins: Bool) {
        self.pins = pins
        self.mayEditPins = mayEditPins
    }

    /// The pins shown, in their order.
    package var shown: [TimelineItem] {
        pins.compactMap { pin in
            if case .shown(_, let item) = pin { item } else { nil }
        }
    }

    /// The count the header's Pins tab shows: the displayable pins resolved so far.
    package var count: Int {
        shown.count
    }
}

/// One listed pin.
nonisolated package enum PinnedListItem: Sendable, Equatable {
    /// Its event as a timeline row shows it.
    case shown(EventId, TimelineItem)
    /// The store lacks it and the fetch by ID has not answered for good.
    case resolving(EventId)

    /// The pinned event.
    package var event: EventId {
        switch self {
        case .shown(let event, _), .resolving(let event): event
        }
    }
}

/// The pinned list's live query.
nonisolated package struct PinnedListDefinition: LiveQueryDefinition {
    /// This device of the account: its user decides authorship and the power to pin, the device the authenticity of
    /// decrypted pins.
    package let own: OwnDevice

    /// A definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The inputs inside the room a pin is made of: the list itself and the power levels (room state), the senders'
    /// names and the account's membership, the events (a fetch by ID marks `timeline`), their edits, decryptions and
    /// redactions.
    private static let roomInputs: Set<InputKind> = [.roomState, .membership, .timeline, .relations, .decryption, .redactions]

    /// The room's inputs, account data (ignored users, marked at the rooms they share) and trust, which decides a
    /// decrypted pin's authenticity at read time.
    package var interest: Set<InputKind> {
        Self.roomInputs.union([.accountData, .trust])
    }

    /// A change of a room input inside the room, account data marked at the room, and a trust change wherever it is
    /// marked concern it.
    package func touches(_ changes: DirtySet, parameters: PinnedListParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: Self.roomInputs, room: parameters.room)
            || !changes.restricted(to: [.accountData], .room(parameters.room)).isEmpty
            || ChangeMatch.touches(changes, kinds: [.trust])
    }

    /// The room's ordinary pins in the event's order, each read as a quoted event is, and whether the account may change
    /// the list.
    package func read(_ parameters: PinnedListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PinnedListPage {
        guard case .interned(let nid) = try snapshot.lookup(parameters.room) else {
            return PinnedListPage(entries: [], mayEditPins: false, serverNotices: .untagged)
        }
        let pins = try PinnedEventsReading(plaintext: DecryptedRelationPlaintext()).pins(of: parameters.room, in: snapshot)
        let ordinary = pins.entries.compactMap { entry -> EventId? in
            switch entry.standing {
            case .notDisplayable, .activeNotice: nil
            case .local, .unknown: entry.event
            }
        }
        var entries: [PinnedSource] = []
        if !ordinary.isEmpty {
            let reader = SourceEventReader(room: parameters.room, own: own, clear: try ClearArrival.room(nid, in: snapshot))
            for event in ordinary {
                entries.append(PinnedSource(event: event, source: try reader.referenced(event, reactions: true, in: snapshot)))
            }
        }
        let verdict = try PinnedEventsReading.mayEditPins(as: own.user, in: parameters.room, snapshot: snapshot)
        return PinnedListPage(entries: entries, mayEditPins: verdict == .allowed, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot))
    }

    /// The listed pins: each stored one as a timeline row shows it, unless it shows nothing a pin can (a redaction or a
    /// state change that raced the classification, a hidden or blocked event); each missing one resolving while its
    /// fetch may still bring it, and left out once the server refused it or does not have it.
    package func build(_ page: PinnedListPage, parameters: PinnedListParameters, prior: Prior<PinnedListOutput>) -> PinnedListOutput {
        let classifier = EventClassifier(account: own.user, thread: .main, serverNotices: page.serverNotices, formatter: parameters.formatter)
        var pins: [PinnedListItem] = []
        for entry in page.entries {
            switch classifier.referenced(entry.source) {
            case .shown(let content) where Self.isMessage(content):
                pins.append(.shown(entry.event, TimelineItem(id: .item(.event(entry.event)), content: content)))
            case .missing(let missing) where missing.needsFetch:
                pins.append(.resolving(entry.event))
            case .shown, .missing, .notShown, .blocked:
                continue
            }
        }
        return PinnedListOutput(pins: pins, mayEditPins: page.mayEditPins)
    }

    /// Whether `content` is a message a pin shows: a message, media, a location, a poll, a call event, or the
    /// transcript's placeholder of one it cannot show yet.
    static func isMessage(_ content: TimelineItemContent) -> Bool {
        switch content {
        case .message, .media, .location, .call, .poll, .awaitingDecryption, .undecryptable, .unsupported, .fromUnverifiedDevice: true
        case .verificationRequest, .stateChange, .collapsedRun, .redacted, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing: false
        }
    }
}

/// What the pinned list reads: a room, its times formatted by a formatter.
nonisolated package struct PinnedListParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The formatter of times.
    package let formatter: TimeFormatter

    /// The pins of `room`, their times formatted by `formatter`.
    package init(room: RoomId, formatter: TimeFormatter) {
        self.room = room
        self.formatter = formatter
    }
}

/// One snapshot's pins.
nonisolated package struct PinnedListPage: Sendable {
    /// The ordinary pins that may be displayable, in the event's order.
    let entries: [PinnedSource]
    /// Whether the account may change the list.
    let mayEditPins: Bool
    /// Whether the room is the server-notices room, read in the same snapshot (DC 9.9).
    let serverNotices: ServerNoticeRoom
}

/// One pin with what the snapshot holds of its event.
nonisolated struct PinnedSource: Sendable {
    /// The pinned event.
    let event: EventId
    /// What the snapshot holds of it.
    let source: ReferencedSource
}
