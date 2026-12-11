import FabricCore
import FabricProtocol
import FabricVoIP
import Synchronization

/// A media engine that records every operation and answers at once, with streams the test feeds.
///
/// It never suspends unless a test holds an operation (`holdNext(_:)`), so a registry call returns only after every
/// effect it caused has run; `failNext` makes the next throwing operation fail.
final class FakeEngine: CallMediaEngine {
    /// The recorded state.
    private let state = Mutex(EngineState())

    /// Media sessions prepared and not ended.
    var live: Set<MediaSessionID> {
        state.withLock { Set($0.requests.keys).subtracting($0.ended) }
    }

    /// Every prepared session's request, by session.
    var requests: [MediaSessionID: MediaSessionRequest] {
        state.withLock { $0.requests }
    }

    /// Every operation in order.
    var operations: [EngineOperation] {
        state.withLock { $0.operations }
    }

    /// The servers each session was handed after it was prepared, with how many operations had run before, in order.
    var iceServerUpdates: [IceServerUpdate] {
        state.withLock { $0.iceServerUpdates }
    }

    /// Records the servers.
    func setIceServers(_ session: MediaSessionID, _ servers: [IceServer]) async {
        state.withLock { $0.iceServerUpdates.append(IceServerUpdate(session: session, servers: servers, after: $0.operations.count)) }
    }

    /// Sessions whose event stream was finished.
    var finishedStreams: Set<MediaSessionID> {
        state.withLock { $0.finished }
    }

    /// Makes the next `prepare`, `makeOffer`, `answer`, `accept`, `shareScreen` or `addVideo` throw `failure`.
    func failNext(_ failure: CallMediaFailure) {
        state.withLock { $0.failure = failure }
    }

    /// Makes the next `prepare` park until `releaseParked()`, so a test can act while it is in flight.
    func holdNextPrepare() {
        holdNext(.prepare)
    }

    /// Makes the next `operation` park until `releaseParked()`, so a test can deliver a collision, an expiry or a
    /// media event while it is in flight; the operation records itself and returns its result only once released.
    func holdNext(_ operation: ParkableOperation) {
        state.withLock { $0.hold = .holdNext(operation) }
    }

    /// Returns once a held operation has parked.
    func parked() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let parkedAlready = state.withLock { state -> Bool in
                guard case .parked = state.hold else {
                    state.parkedWaiter = continuation
                    return false
                }
                return true
            }
            if parkedAlready {
                continuation.resume()
            }
        }
    }

    /// Lets a parked `prepare` continue.
    func releaseParked() {
        let parked = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard case .parked(let continuation) = state.hold else {
                return nil
            }
            state.hold = .none
            return continuation
        }
        parked?.resume()
    }

    /// Yields `event` on `session`'s stream.
    func emit(_ event: CallMediaEvent, on session: MediaSessionID) {
        _ = state.withLock { $0.streams[session]?.continuation.yield(event) }
    }

    /// Creates a session.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        await parkIfHeld(.prepare)
        return try state.withLock { state throws(CallMediaFailure) in
            try state.consumeFailure()
            state.next += 1
            let session = MediaSessionID(state.next)
            state.requests[session] = request
            let events = TrackedStream<CallMediaEvent>.makeStream()
            state.streams[session] = EventStream(stream: events.stream, continuation: events.continuation)
            state.operations.append(.prepare(session))
            return session
        }
    }

    /// Returns an offer; a restart offer carries an `a=ice-options:restart` marker line.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        await parkIfHeld(.makeOffer)
        return try state.withLock { state throws(CallMediaFailure) in
            try state.consumeFailure(for: session)
            state.operations.append(.makeOffer(session, restart))
            let marker = restart == .restart ? "a=ice-options:restart\r\n" : ""
            return SignallingPayload(SessionDescription(type: .offer, sdp: CallContent.sdp(video: false) + marker))
        }
    }

    /// Returns an answer.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        await parkIfHeld(.answer)
        return try state.withLock { state throws(CallMediaFailure) in
            try state.consumeFailure(for: session)
            state.operations.append(.answer(session))
            return SignallingPayload(SessionDescription(type: .answer, sdp: CallContent.sdp(video: false)))
        }
    }

    /// Records the remote answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        try state.withLock { state throws(CallMediaFailure) in
            try state.consumeFailure(for: session)
            state.operations.append(.accept(session))
        }
    }

    /// Records remote candidates.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {
        state.withLock { $0.operations.append(.addRemote(session, candidates.elements.count)) }
    }

    /// Records a mute change.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {
        self.state.withLock { $0.operations.append(.setMute(session, track, state)) }
    }

    /// Records a tone sent.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {
        state.withLock { $0.operations.append(.sendTone(session, tone)) }
    }

    /// What the media says of tones when asked again; nil tells nothing.
    var keypadNow: KeypadAvailability? {
        get { state.withLock { $0.keypadNow } }
        set { state.withLock { $0.keypadNow = newValue } }
    }

    /// Answers as the media would now (`keypadNow`).
    func keypad(of session: MediaSessionID) async -> KeypadAvailability? {
        keypadNow
    }

    /// Records a screen shared again, or throws the pending failure.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {
        try state.withLock { state throws(CallMediaFailure) in
            try state.consumeFailure(for: session)
            state.operations.append(.shareScreen(session, selection))
        }
    }

    /// Records a hold or resume.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {
        state.withLock { $0.operations.append(.setHold(session, change)) }
    }

    /// Records an added track, or throws the pending failure.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        await parkIfHeld(.addVideo)
        try state.withLock { state throws(CallMediaFailure) in
            try state.consumeFailure(for: session)
            state.operations.append(.addVideo(session, video))
        }
    }

    /// Records a removed track.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {
        state.withLock { $0.operations.append(.removeVideo(session, stream)) }
    }

    /// Records a rollback.
    func rollback(_ session: MediaSessionID) async {
        state.withLock { $0.operations.append(.rollback(session)) }
    }

    /// Records a stream description.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {
        state.withLock { $0.operations.append(.describeRemote(session, description)) }
    }

    /// The session's stream; a finished one for an unknown session.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        if let stream = state.withLock({ $0.streams[session]?.stream }) {
            return stream
        }
        let finished = TrackedStream<CallMediaEvent>.makeStream()
        finished.continuation.finish()
        return finished.stream
    }

    /// Parks until `releaseParked()` when the test held the next `operation`, waking a test waiting in `parked()`.
    private func parkIfHeld(_ operation: ParkableOperation) async {
        guard state.withLock({ $0.hold == .holdNext(operation) }) else {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.hold = .parked(continuation)
                defer { state.parkedWaiter = nil }
                return state.parkedWaiter
            }
            waiter?.resume()
        }
    }

    /// Ends a session and finishes its stream.
    func end(_ session: MediaSessionID) async {
        await parkIfHeld(.end)
        let stream = state.withLock { state -> EventStream? in
            state.ended.insert(session)
            state.finished.insert(session)
            state.operations.append(.end(session))
            return state.streams[session]
        }
        stream?.continuation.finish()
    }
}

/// One recorded engine operation.
enum EngineOperation: Sendable, Equatable {
    /// `prepare` created this session.
    case prepare(MediaSessionID)
    /// `makeOffer`.
    case makeOffer(MediaSessionID, IceRestart)
    /// `answer`.
    case answer(MediaSessionID)
    /// `accept`.
    case accept(MediaSessionID)
    /// `addRemote` with this many candidates.
    case addRemote(MediaSessionID, Int)
    /// `setMute`.
    case setMute(MediaSessionID, LocalTrackKind, MuteState)
    /// `sendTone`.
    case sendTone(MediaSessionID, DialTone)
    /// `describeRemoteStreams`.
    case describeRemote(MediaSessionID, RemoteStreamDescription)
    /// `shareScreen`.
    case shareScreen(MediaSessionID, ScreenShareSelection)
    /// `setHold`.
    case setHold(MediaSessionID, HoldChange)
    /// `addVideo`.
    case addVideo(MediaSessionID, AddedVideo)
    /// `removeVideo`.
    case removeVideo(MediaSessionID, MediaStreamID)
    /// `rollback`.
    case rollback(MediaSessionID)
    /// `end`.
    case end(MediaSessionID)
}

/// The fake's state.
private struct EngineState: Sendable {
    /// The last session number.
    var next: UInt64 = 0
    /// Requests by session.
    var requests: [MediaSessionID: MediaSessionRequest] = [:]
    /// Ended sessions.
    var ended: Set<MediaSessionID> = []
    /// Sessions whose stream was finished.
    var finished: Set<MediaSessionID> = []
    /// Event streams by session.
    var streams: [MediaSessionID: EventStream] = [:]
    /// Operations in order.
    var operations: [EngineOperation] = []
    /// Servers handed after preparation.
    var iceServerUpdates: [IceServerUpdate] = []
    /// The failure the next throwing operation reports.
    var failure: CallMediaFailure?
    /// What the media says of tones when asked again.
    var keypadNow: KeypadAvailability?
    /// Whether the next held operation parks.
    var hold: OperationHold = .none
    /// A test waiting for a `prepare` to park.
    var parkedWaiter: CheckedContinuation<Void, Never>?

    /// Throws and clears the pending failure.
    mutating func consumeFailure() throws(CallMediaFailure) {
        if let failure {
            self.failure = nil
            throw failure
        }
    }

    /// Throws the pending failure, or `unknownSession` for a session that was never prepared or already ended.
    mutating func consumeFailure(for session: MediaSessionID) throws(CallMediaFailure) {
        try consumeFailure()
        guard requests[session] != nil, !ended.contains(session) else {
            throw .unknownSession
        }
    }
}

/// Servers handed to a prepared session, and how many engine operations had run before.
struct IceServerUpdate: Sendable, Equatable {
    /// The session.
    let session: MediaSessionID
    /// The servers.
    let servers: [IceServer]
    /// The operations recorded before it.
    let after: Int
}

/// An engine operation a test can hold in flight.
enum ParkableOperation: Sendable, Equatable {
    /// `prepare`.
    case prepare
    /// `makeOffer`.
    case makeOffer
    /// `answer`.
    case answer
    /// `addVideo`.
    case addVideo
    /// `end`.
    case end
}

/// Whether an operation parks.
private enum OperationHold: Sendable, Equatable {
    /// Every operation runs at once.
    case none
    /// The next call of this operation parks.
    case holdNext(ParkableOperation)
    /// One is parked on this continuation.
    case parked(CheckedContinuation<Void, Never>)

    /// Compares the cases and the held operation, not the continuation.
    static func == (lhs: OperationHold, rhs: OperationHold) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none), (.parked, .parked): true
        case (.holdNext(let left), .holdNext(let right)): left == right
        case (.none, _), (.holdNext, _), (.parked, _): false
        }
    }
}

/// One session's event stream.
private struct EventStream: Sendable {
    /// The stream handed to the registry.
    let stream: TrackedStream<CallMediaEvent>
    /// Its feeding side.
    let continuation: TrackedStream<CallMediaEvent>.Continuation
}
