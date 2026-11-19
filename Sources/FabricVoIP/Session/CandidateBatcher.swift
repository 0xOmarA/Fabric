internal import FabricCore
internal import FabricProtocol

/// Local ICE candidate batching (spec "ICE Candidate Batching", ES 1.6.4).
///
/// Candidates gathered before the invite or answer is sent are embedded in its SDP; the ones gathered after
/// are collected for a window (2 s after an invite, 500 ms after an answer) and sent as one batch; the rest
/// are held until gathering completes and then sent with the end-of-candidates marker. A session restarting
/// ICE starts a new window when its negotiation description is sent.
struct CandidateBatcher: Sendable, Equatable {
    /// How long candidates are embedded before the description is sent anyway.
    static let earlyWindow = Duration.milliseconds(200)
    /// The batch window after an invite.
    static let inviteWindow = Duration.seconds(2)
    /// The batch window after an answer or a negotiation description.
    static let answerWindow = Duration.milliseconds(500)

    /// Where batching stands.
    private var stage: BatchStage = .early([], gathering: .ongoing)

    /// Records a gathered local candidate.
    mutating func add(_ candidate: SignallingPayload<IceCandidate>) {
        switch stage {
        case .early(let collected, let gathering): stage = .early(collected + [candidate], gathering: gathering)
        case .window(let collected, let until): stage = .window(collected + [candidate], until: until)
        case .trailing(let collected): stage = .trailing(collected + [candidate])
        case .finished: return
        }
    }

    /// Records that gathering completed; returns the batch to send now (the held candidates and the marker),
    /// empty while the description is not yet sent.
    mutating func gatheringComplete() -> [SignallingPayload<IceCandidate>] {
        switch stage {
        case .early(let collected, _):
            stage = .early(collected, gathering: .complete)
            return []
        case .window(let collected, _), .trailing(let collected):
            stage = .finished
            return collected + [.endOfCandidates]
        case .finished:
            return []
        }
    }

    /// Whether local gathering has completed before the description was sent.
    var earlyGathering: GatheringState {
        switch stage {
        case .early(_, let gathering): gathering
        case .window, .trailing, .finished: .ongoing
        }
    }

    /// The candidates gathered before the description, to embed in it.
    var early: [SignallingPayload<IceCandidate>] {
        switch stage {
        case .early(let collected, _): collected
        case .window, .trailing, .finished: []
        }
    }

    /// Records that the description was sent with the early candidates embedded except `unplaced`; returns the
    /// batch to send now (when gathering had already completed, everything with the marker).
    mutating func descriptionSent(unplaced: [SignallingPayload<IceCandidate>], window: Duration, at now: ClockReading)
        -> [SignallingPayload<IceCandidate>]
    {
        switch earlyGathering {
        case .complete:
            stage = .finished
            return unplaced + [.endOfCandidates]
        case .ongoing:
            stage = .window(unplaced, until: now.advanced(by: window))
            return []
        }
    }

    /// Starts collecting for a new description (an ICE restart): gathering begins again.
    mutating func restart() {
        stage = .early([], gathering: .ongoing)
    }

    /// The peer's negotiate offer is being answered outside a negotiation of this device's: once the earlier batching has
    /// finished, a new description collects again, so the candidates an ICE restart of the peer makes this side gather
    /// before the answer is sent are embedded in it instead of dropped; batching still under way for an earlier
    /// description goes on.
    mutating func answering() {
        if case .finished = stage {
            restart()
        }
    }

    /// The offer the candidates were gathered for was rolled back: they belong to no description, so the ones held are
    /// dropped and later ones of that gathering too.
    mutating func discard() {
        stage = .finished
    }

    /// The end of the current window, when one is open.
    var deadline: ClockReading? {
        switch stage {
        case .window(_, let until): until
        case .early, .trailing, .finished: nil
        }
    }

    /// Closes a window that ended by `now`; returns its batch.
    mutating func due(at now: ClockReading) -> [SignallingPayload<IceCandidate>] {
        guard case .window(let collected, let until) = stage, until <= now else {
            return []
        }
        stage = .trailing([])
        return collected
    }
}

/// Whether local gathering has completed.
enum GatheringState: Sendable, Equatable {
    /// Candidates may still arrive.
    case ongoing
    /// The engine reported the end of gathering.
    case complete
}

/// Where batching stands.
private enum BatchStage: Sendable, Equatable {
    /// Before the description is sent: candidates are embedded in it.
    case early([SignallingPayload<IceCandidate>], gathering: GatheringState)
    /// After it, collecting one batch until the window ends.
    case window([SignallingPayload<IceCandidate>], until: ClockReading)
    /// After the window: held until gathering completes.
    case trailing([SignallingPayload<IceCandidate>])
    /// The marker was sent.
    case finished
}
