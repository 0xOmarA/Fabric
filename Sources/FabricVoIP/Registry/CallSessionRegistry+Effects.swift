internal import FabricCore
internal import FabricProtocol
internal import os

/// How the registry runs sessions: installing them, applying inputs, carrying out their effects in order,
/// retiring ended sessions and waking up for deadlines.
extension CallSessionRegistry {
    /// Adds a session with its first effects and publishes it.
    func install(_ session: CallSession, effects: [CallSessionEffect]) -> SessionSerial {
        let serial = nextSerial
        nextSerial = serial.next
        slots[serial] = SessionSlot(session: session, queue: effects)
        sleepMarks[serial] = sleepMark
        rooms[session.call.room] = serial
        publish(session.snapshot)
        return serial
    }

    /// Applies one input and carries out the effects it produced.
    func process(_ serial: SessionSerial, _ input: CallSessionInput) async {
        apply(input, to: serial)
        await drain(serial)
        reschedule()
    }

    /// Applies one input to a session's machine and queues its effects; an ended session leaves its room.
    func apply(_ input: CallSessionInput, to serial: SessionSerial) {
        guard var slot = slots[serial] else {
            return
        }
        let before = slot.session.snapshot
        slot.queue += slot.session.handle(input, at: clock.now)
        slots[serial] = slot
        let after = slot.session.snapshot
        if case .ended(let reason) = after.phase, rooms[after.call.room] == serial {
            rooms[after.call.room] = nil
            remember(FinishedCall(call: after.call, reason: reason))
        }
        if before != after {
            publish(after)
        }
    }

    /// Carries out a session's queued effects in order, unless another call is already doing so; the results
    /// are applied as they arrive, and their effects join the queue.
    func drain(_ serial: SessionSerial) async {
        guard let slot = slots[serial], case .idle = slot.drain else {
            return
        }
        slots[serial]?.drain = .running
        while let effect = dequeue(serial) {
            if let input = await execute(effect, for: serial) {
                apply(input, to: serial)
            }
        }
        slots[serial]?.drain = .idle
        retireIfDone(serial)
        reschedule()
        // A replacement might already be answering while the old call finished releasing its audio.
        if !preparingMedia, mediaOwners.isEmpty,
            let waiting = slots.first(where: { key, slot in
                guard case .prepare? = slot.queue.first else { return false }
                return key != serial && slot.drain == .idle
            })
        {
            await drain(waiting.key)
        }
    }

    /// Removes and returns a session's next effect.
    private func dequeue(_ serial: SessionSerial) -> CallSessionEffect? {
        guard var slot = slots[serial], let next = slot.queue.first else {
            return nil
        }
        if case .prepare = next, slot.session.phase.activity == .active, preparingMedia || !mediaOwners.isEmpty {
            return nil
        }
        slot.queue.removeFirst()
        slots[serial] = slot
        return next
    }

    /// Carries out one effect and returns the input its result becomes.
    private func execute(_ effect: CallSessionEffect, for serial: SessionSerial) async -> CallSessionInput? {
        switch effect {
        case .prepare(let capture):
            guard slots[serial]?.session.phase.activity == .active else {
                return nil
            }
            preparingMedia = true
            defer { preparingMedia = false }
            let servers = await iceServers.iceServers()
            await noteServersDue()
            guard slots[serial]?.session.phase.activity == .active else {
                return nil
            }
            do {
                let session = try await engine.prepare(MediaSessionRequest(iceServers: servers, capture: capture))
                attach(session, to: serial)
                return .engine(.prepared(session))
            } catch {
                return .engine(.failed(error))
            }
        case .refreshIceServers(let session):
            await engine.setIceServers(session, await iceServers.iceServers())
            await noteServersDue()
            return nil
        case .makeOffer(let session, let restart):
            do {
                return .engine(.offerMade(session, try await engine.makeOffer(session, restart)))
            } catch {
                return .engine(.failed(error))
            }
        case .answer(let session, let offer):
            do {
                return .engine(.answerMade(session, try await engine.answer(session, offer)))
            } catch {
                return .engine(.failed(error))
            }
        case .accept(let session, let answer):
            do {
                try await engine.accept(session, answer)
                return .engine(.accepted(session))
            } catch {
                return .engine(.failed(error))
            }
        case .setHold(let session, let change):
            await engine.setHold(session, change)
            return nil
        case .addVideo(let session, let video):
            do {
                try await engine.addVideo(session, video)
                return .engine(.videoAdded(session, video.stream))
            } catch {
                return .engine(.videoRefused(session, error))
            }
        case .removeVideo(let session, let stream):
            await engine.removeVideo(session, stream)
            return nil
        case .rollback(let session):
            await engine.rollback(session)
            return nil
        case .report(let ticket, let outcome):
            finish(ticket, outcome)
            return nil
        case .addRemote(let session, let candidates):
            await engine.addRemote(session, candidates)
            return nil
        case .setMute(let session, let track, let state):
            await engine.setMute(session, track, state)
            return nil
        case .sendTone(let session, let tone):
            await engine.sendTone(session, tone)
            return nil
        case .describeRemote(let session, let description):
            await engine.describeRemoteStreams(session, description)
            return nil
        case .shareScreen(let session, let selection, let ticket):
            do {
                try await engine.shareScreen(session, selection)
                finish(ticket, .sharing)
                return .engine(.screenShared(session))
            } catch .unknownSession {
                finish(ticket, .noScreenStream)
                return nil
            } catch {
                finish(ticket, .refused(error))
                return nil
            }
        case .endMedia(let session):
            await engine.end(session)
            detach(session, from: serial)
            return nil
        case .send(let ticket, let signal):
            do {
                try await sender.submit(signal, reporter: reporter(for: serial, ticket))
                return nil
            } catch {
                Log.voip.notice("call signalling not submitted: \(ticket, privacy: .public)")
                return .signalling(ticket, .failed(error))
            }
        case .cancelSignalling(let call):
            await sender.cancelPending(call)
            return nil
        }
    }

    /// Hands a share's outcome to its waiting caller, or keeps it until the caller asks.
    private func finish(_ ticket: ShareTicket, _ outcome: ScreenShareOutcome) {
        switch shares[ticket] {
        case .awaited(let caller):
            shares[ticket] = nil
            caller.resume(returning: outcome)
        case .running:
            shares[ticket] = .finished(outcome)
        case .finished, nil:
            return
        }
    }

    /// Hands a change's outcome to its waiting caller, or keeps it until the caller asks.
    private func finish(_ ticket: ChangeTicket, _ outcome: MediaChangeOutcome) {
        switch changes[ticket] {
        case .awaited(let caller):
            changes[ticket] = nil
            caller.resume(returning: outcome)
        case .running:
            changes[ticket] = .finished(outcome)
        case .finished, nil:
            return
        }
    }

    /// The outcome of a change: at once when the session already reported it, otherwise once it does.
    func outcome(of ticket: ChangeTicket) async -> MediaChangeOutcome {
        await TrackedContinuation.wait { (caller: TrackedResumer<MediaChangeOutcome, Never>) in
            switch changes[ticket] {
            case .finished(let outcome):
                changes[ticket] = nil
                caller.resume(returning: outcome)
            case .running:
                changes[ticket] = .awaited(caller)
            case .awaited, nil:
                caller.resume(returning: .failed(.callEnded))
            }
        }
    }

    /// The outcome of a change when the session already reported it, collecting it; nothing otherwise.
    func settledOutcome(of ticket: ChangeTicket) -> MediaChangeOutcome? {
        guard case .finished(let outcome) = changes[ticket] else {
            return nil
        }
        changes[ticket] = nil
        return outcome
    }

    /// The outcome of a share: at once when the engine already answered, otherwise once it does.
    func outcome(of ticket: ShareTicket) async -> ScreenShareOutcome {
        await TrackedContinuation.wait { (caller: TrackedResumer<ScreenShareOutcome, Never>) in
            switch shares[ticket] {
            case .finished(let outcome):
                shares[ticket] = nil
                caller.resume(returning: outcome)
            case .running:
                shares[ticket] = .awaited(caller)
            case .awaited, nil:
                caller.resume(returning: .noScreenStream)
            }
        }
    }

    /// Records a prepared media session and asks `run()` to follow its events.
    private func attach(_ session: MediaSessionID, to serial: SessionSerial) {
        mediaOwners[session] = serial
        jobSink.yield(.follow(session))
    }

    /// Forgets a released media session; its event stream ends with the engine's `end`.
    private func detach(_ session: MediaSessionID, from serial: SessionSerial) {
        mediaOwners[session] = nil
    }

    /// The reporter of one send: progress goes back to the session that submitted it.
    private func reporter(for serial: SessionSerial, _ ticket: SignalTicket) -> CallSignalReporter {
        CallSignalReporter { [weak self] progress in
            await self?.signalProgress(progress, of: ticket, in: serial)
        }
    }

    /// Applies a send's progress.
    private func signalProgress(_ progress: CallSignalProgress, of ticket: SignalTicket, in serial: SessionSerial) async {
        await process(serial, .signalling(ticket, progress))
    }

    /// Retires an ended session whose effects have all run.
    private func retireIfDone(_ serial: SessionSerial) {
        guard let slot = slots[serial], case .ended = slot.session.phase, slot.queue.isEmpty, case .idle = slot.drain
        else {
            return
        }
        for (session, owner) in mediaOwners where owner == serial {
            mediaOwners[session] = nil
        }
        slots[serial] = nil
        sleepMarks[serial] = nil
    }

    /// Remembers a finished call, forgetting the oldest beyond the bound.
    private func remember(_ call: FinishedCall) {
        finished.append(call)
        if finished.count > Self.finishedMemory {
            finished.removeFirst(finished.count - Self.finishedMemory)
        }
    }

    /// Publishes a snapshot to every observer.
    private func publish(_ snapshot: CallSessionSnapshot) {
        for (key, continuation) in observers {
            if case .terminated = continuation.yield(snapshot) {
                observers[key] = nil
            }
        }
    }

    /// Asks `run()` for a wake-up at the earliest deadline of any session when it changed; a wake-up for an
    /// older deadline that fires later finds nothing due.
    func reschedule() {
        let holdsMedia = slots.values.contains { $0.session.phase.mediaSession != nil }
        let next = (slots.values.compactMap(\.session.deadline) + [holdsMedia ? serversDue : nil].compactMap(\.self)).min()
        guard next != timer else {
            return
        }
        timer = next
        if let next {
            jobSink.yield(.wake(next))
        }
    }

    /// Reads when the relay credentials held now are due again, so a call that lasts that long fetches new ones before
    /// they run out (`fireDueTimers`).
    func noteServersDue() async {
        let now = clock.now
        switch await iceServers.untilRefresh() {
        case .some(let remaining) where remaining <= .zero:
            serversDue = now.advanced(by: serversRetry)
            serversRetry = min(serversRetry * 2, Self.serversLongestRetry)
        case .some(let remaining):
            serversDue = now.advanced(by: remaining)
            serversRetry = Self.serversFirstRetry
        case .none:
            serversDue = nil
            serversRetry = Self.serversFirstRetry
        }
        reschedule()
    }

    /// The wake-up for `deadline` fired.
    func woke(at deadline: ClockReading) async {
        if timer == deadline {
            timer = nil
        }
        await fireDueTimers()
    }
}

/// One session and the work the registry still does for it.
struct SessionSlot: Sendable {
    /// The machine.
    var session: CallSession
    /// Effects not yet carried out, in order.
    var queue: [CallSessionEffect]
    /// Whether a call is carrying them out.
    var drain: DrainState = .idle
}

/// Whether a session's effects are being carried out.
enum DrainState: Sendable, Equatable {
    /// Nobody is running them.
    case idle
    /// A call is running them; new effects join its queue.
    case running
}
