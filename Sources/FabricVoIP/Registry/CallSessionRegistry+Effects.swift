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
    }

    /// Removes and returns a session's next effect.
    private func dequeue(_ serial: SessionSerial) -> CallSessionEffect? {
        guard var slot = slots[serial], !slot.queue.isEmpty else {
            return nil
        }
        let effect = slot.queue.removeFirst()
        slots[serial] = slot
        return effect
    }

    /// Carries out one effect and returns the input its result becomes.
    private func execute(_ effect: CallSessionEffect, for serial: SessionSerial) async -> CallSessionInput? {
        switch effect {
        case .prepare(let capture):
            let servers = await iceServers.iceServers()
            do {
                let session = try await engine.prepare(MediaSessionRequest(iceServers: servers, capture: capture))
                attach(session, to: serial)
                return .engine(.prepared(session))
            } catch {
                return .engine(.failed(error))
            }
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
        case .addRemote(let session, let candidates):
            await engine.addRemote(session, candidates)
            return nil
        case .setMute(let session, let track, let state):
            await engine.setMute(session, track, state)
            return nil
        case .endMedia(let session):
            await engine.end(session)
            detach(session, from: serial)
            return nil
        case .send(let ticket, let signal):
            do {
                try await sender.submit(signal, reporter: reporter(for: serial, ticket))
                return nil
            } catch {
                Log.voip.notice("call signalling not submitted: \(ticket.description, privacy: .public)")
                return .signalling(ticket, .failed(error))
            }
        case .cancelSignalling(let call):
            await sender.cancelPending(call)
            return nil
        }
    }

    /// Records a prepared media session and subscribes to its events.
    private func attach(_ session: MediaSessionID, to serial: SessionSerial) {
        mediaOwners[session] = serial
        let events = engine.events(session)
        slots[serial]?.subscriptions[session] = Task {
            for await event in events {
                await deliver(event, from: session)
            }
        }
    }

    /// Forgets a released media session and ends its subscription.
    private func detach(_ session: MediaSessionID, from serial: SessionSerial) {
        mediaOwners[session] = nil
        slots[serial]?.subscriptions.removeValue(forKey: session)?.cancel()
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
        for (session, subscription) in slot.subscriptions {
            subscription.cancel()
            mediaOwners[session] = nil
        }
        slots[serial] = nil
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
        for continuation in observers.values {
            continuation.yield(snapshot)
        }
    }

    /// Schedules the wake-up for the earliest deadline of any session, replacing a different one.
    func reschedule() {
        let next = slots.values.compactMap(\.session.deadline).min()
        guard next != timer?.deadline else {
            return
        }
        timer?.task.cancel()
        timer = next.map { deadline in
            let clock = clock
            return ScheduledWake(
                deadline: deadline,
                task: Task {
                    do {
                        try await clock.sleep(until: deadline)
                    } catch {
                        return
                    }
                    await woke(at: deadline)
                })
        }
    }

    /// The wake-up for `deadline` fired.
    private func woke(at deadline: CallInstant) async {
        if timer?.deadline == deadline {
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
    /// The event subscription of each attached media session.
    var subscriptions: [MediaSessionID: Task<Void, Never>] = [:]
}

/// Whether a session's effects are being carried out.
enum DrainState: Sendable, Equatable {
    /// Nobody is running them.
    case idle
    /// A call is running them; new effects join its queue.
    case running
}

/// A scheduled deadline wake-up.
struct ScheduledWake: Sendable {
    /// The deadline it wakes for.
    let deadline: CallInstant
    /// The sleeping task.
    let task: Task<Void, Never>
}
