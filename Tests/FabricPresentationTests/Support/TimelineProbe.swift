import FabricCore
import FabricPresentation
import FabricStore
import FabricSync

/// A timeline model over a presentation store, driven by hand-run frames: `open` shows the first window, `nextWindow`
/// waits for the window a later commit brings. Nothing waits on a clock: each wait ends when the model applied a read.
@MainActor
struct TimelineProbe {
    /// The model.
    let model: TimelineModel
    /// The frames the model runs on.
    let frames: TestFrames

    /// The timeline of `room` (or of one of its threads) once its first window is applied.
    static func open(
        _ store: PresentationStore, room: RoomId, thread: ThreadSelection = .main, events: any EventFetching = RecordingFetches()
    ) async -> TimelineProbe {
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, events: events), room: room, thread: thread)
        await frames.run { model.statistics.applications == 1 }
        return TimelineProbe(model: model, frames: frames)
    }

    /// The rows shown.
    var rows: [TimelineItem] {
        model.rows
    }

    /// Waits until the model applied one more read than it had when called.
    func nextWindow() async {
        let applied = model.statistics.applications
        await frames.run { model.statistics.applications > applied }
    }

    /// The content of the row of `event`.
    func content(of event: String) -> TimelineItemContent? {
        rows.first { $0.id == .item(.event(try! EventId(event))) }?.content
    }

    /// The events of the rows that show one event, in order.
    var events: [String] {
        rows.compactMap { row -> String? in
            if case .item(.event(let event)) = row.id { event.rawValue } else { nil }
        }
    }
}

extension TimelineItemContent {
    /// The message item, when the row is a message.
    var messageItem: MessageItem? {
        if case .message(let item) = self { item } else { nil }
    }

    /// The media item, when the row is media.
    var mediaItem: MediaItem? {
        if case .media(let item) = self { item } else { nil }
    }

    /// The state change, when the row is one.
    var stateChange: StateChange? {
        if case .stateChange(let item) = self { item.change } else { nil }
    }

    /// The event header, when the row shows one event.
    var eventHeader: EventHeader? {
        switch self {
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
}
