import Foundation

/// The byte pump between a client's stdio and the agent (agent access 3.2, 3.3), shared by the bridge `fabric-mcp` and
/// the test host's relay (3.10), so the third-party client in the tests drives the code that ships.
///
/// It never parses a line: stdin is cut at newlines into numbered chunks, the agent's lines are written to stdout as
/// they arrive, and the agent's frames say what to keep. At a drop it writes the agent's precomputed answers (or, when
/// a reply was cut mid-line, nothing more at all), looks the agent up again for 30 seconds and replays what the agent
/// retained, then every line the agent had not acknowledged.
package actor RelayPump {
    /// Where sessions come from.
    private let upstream: any RelayUpstream
    /// Stdin, stdout and stderr.
    private let terminal: any RelayTerminal
    /// File access for transfers, off the actor.
    private let files: FileWorker
    /// Time for the reconnect window.
    private let clock: any RelayClock
    /// The bounds.
    private let limits: RelayLimits
    /// What every hello carries.
    private let identity: HelloFields
    /// What the bridge keeps for the agent.
    private var journal: RelayJournal
    /// The session state.
    private var link: Link = .starting
    /// The number of the current session, counted from 1; a transfer stops when the session it serves is gone.
    private var sessionNumber = 0
    /// Whether stdout ends inside a line.
    private var outbound: OutboundLine = .betweenLines
    /// Stdin readers waiting for a session to hold more lines.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Transfers queued for the file worker.
    private let fileRequests: AsyncStream<FileRequest>
    /// The producer side of `fileRequests`.
    private let fileQueue: AsyncStream<FileRequest>.Continuation

    /// A pump over the given endpoints; nothing happens until `run()`.
    package init(
        upstream: any RelayUpstream, terminal: any RelayTerminal, files: any RelayFiles, clock: any RelayClock,
        limits: RelayLimits, mode: RelayMode, parent: Int32, relay: RelayIdentity
    ) {
        self.upstream = upstream
        self.terminal = terminal
        self.files = FileWorker(files: files)
        self.clock = clock
        self.limits = limits
        identity = HelloFields(mode: mode, parent: parent, relay: relay)
        journal = RelayJournal(limits: limits)
        (fileRequests, fileQueue) = AsyncStream.makeStream(of: FileRequest.self)
    }

    /// Pumps until stdin ends (`.finished`), the agent closes the session or no agent comes back (`.unavailable`), or
    /// the calling task is cancelled (`.finished`). The first lookup gets the reconnect window too: a registered
    /// service whose agent never answers ends the bridge with the fixed line, as a missing one does (CR-W12-67).
    package func run() async -> RelayExit {
        let first: any RelaySession
        switch await lookUp(before: clock.now() + limits.reconnectWindow) {
        case .session(let session):
            first = session
        case .failed(let failure):
            terminal.writeNotice(Self.notice(for: failure))
            return .unavailable
        case .timedOut:
            terminal.writeNotice(.unavailable)
            return .unavailable
        case .cancelled:
            return .finished
        }
        first.send(.hello(identity.hello(resumed: false)))
        connected(to: first)
        let exit = await withTaskGroup(of: RelayExit.self) { group in
            group.addTask { await self.pumpInput() }
            group.addTask { await self.pumpAgent(from: first) }
            group.addTask { await self.pumpFiles() }
            let exit = await group.next() ?? .finished
            group.cancelAll()
            self.end()
            return exit
        }
        return exit
    }

    /// One lookup raced against the end of the window: whichever comes first decides, the other is cancelled, and a
    /// session that arrives after the window ended is closed.
    private func lookUp(before deadline: Duration) async -> Lookup {
        let upstream = upstream
        let clock = clock
        let outcome = await withTaskGroup(of: Lookup.self) { group in
            group.addTask {
                do throws(RelayConnectFailure) {
                    return .session(try await upstream.connect())
                } catch {
                    return .failed(error)
                }
            }
            group.addTask {
                do {
                    try await clock.sleep(until: deadline)
                    return .timedOut
                } catch {
                    return .cancelled
                }
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            for await late in group {
                if case .session(let session) = late {
                    session.close()
                }
            }
            return first
        }
        guard !Task.isCancelled else {
            if case .session(let session) = outcome {
                session.close()
            }
            return .cancelled
        }
        return outcome
    }

    /// Makes `session` the current one.
    private func connected(to session: any RelaySession) {
        sessionNumber += 1
        link = .connected(session)
    }

    /// Reads stdin and forwards or holds each line event.
    private func pumpInput() async -> RelayExit {
        var splitter = LineSplitter(limits: limits)
        while !Task.isCancelled, let bytes = await terminal.read(maximum: limits.chunkBytes) {
            for event in splitter.consume(bytes) {
                guard await accept(event) else {
                    return .finished
                }
            }
            await drainSession()
        }
        return .finished
    }

    /// Journals one inbound event and sends it when a session exists; while reconnecting it waits rather than hold
    /// more than the bounds allow. Answers `false` once the pump has ended.
    private func accept(_ event: InboundEvent) async -> Bool {
        while case .reconnecting = link, !journal.canHold(event) {
            await withCheckedContinuation { waiters.append($0) }
        }
        switch link {
        case .ended:
            return false
        case .starting, .reconnecting:
            journal.record(event)
        case .connected(let session):
            journal.record(event)
            session.send(Self.frame(for: event))
        }
        return true
    }

    /// Relays the agent's frames, session after session, until the pump must end.
    private func pumpAgent(from first: any RelaySession) async -> RelayExit {
        var session = first
        while true {
            for await frame in session.frames {
                if let exit = handle(frame) {
                    return exit
                }
            }
            guard !Task.isCancelled else {
                return .finished
            }
            if let exit = dropped() {
                return exit
            }
            switch await reconnect() {
            case .session(let next):
                session = next
            case .cancelled:
                return .finished
            case .unverified:
                terminal.writeNotice(.unverified)
                return .unavailable
            case .gaveUp:
                for answer in journal.takeGiveUpAnswers() {
                    terminal.writeOutput(answer + Self.newline)
                }
                terminal.writeNotice(.agentGone)
                return .unavailable
            }
        }
    }

    /// Applies one agent frame; answers an exit when the agent closed the session.
    private func handle(_ frame: AgentFrame) -> RelayExit? {
        switch frame {
        case .line(let bytes, let settles):
            terminal.writeOutput(bytes + Self.newline)
            outbound = .betweenLines
            if let settles {
                journal.settle(settles)
            }
        case .lineChunk(let bytes):
            terminal.writeOutput(bytes)
            outbound = .partWritten
        case .lineEnd(let settles):
            terminal.writeOutput(Self.newline)
            outbound = .betweenLines
            if let settles {
                journal.settle(settles)
            }
        case .received(let seq):
            journal.acknowledge(seq)
        case .retain(let seq, let bytes, let note):
            journal.retain(seq, bytes: bytes, note: note)
        case .release(let seq):
            journal.release(seq)
        case .onDrop(let seq, let bytes):
            journal.storeDropAnswer(seq, bytes: bytes)
        case .onGiveUp(let seq, let bytes):
            journal.storeGiveUpAnswer(seq, bytes: bytes)
        case .settled(let seq):
            journal.settle(seq)
        case .statFile(let transfer, let path):
            fileQueue.yield(.stat(transfer: transfer, path: path))
        case .readFile(let transfer, let path, let expected, let maxBytes):
            fileQueue.yield(.read(transfer: transfer, path: path, expected: expected, maxBytes: maxBytes))
        case .close(let reason):
            terminal.writeNotice(reason.notice)
            return .unavailable
        }
        return nil
    }

    /// What the bridge does at the moment a session drops (3.3), in order: a reply cut mid-line ends everything with
    /// nothing more on stdout; otherwise every unsettled drop answer is written once; a line that can be neither
    /// answered nor replayed ends the bridge. Answers `nil` when a reconnect should follow.
    private func dropped() -> RelayExit? {
        link = .reconnecting
        if case .partWritten = outbound {
            terminal.writeNotice(.replyCut)
            return .unavailable
        }
        for answer in journal.takeDropAnswers() {
            terminal.writeOutput(answer + Self.newline)
        }
        if journal.holdsALineItCannotReplay {
            terminal.writeNotice(.requestCut)
            return .unavailable
        }
        return nil
    }

    /// Looks the agent up again until the window ends, each lookup raced against the window's end; a new session gets
    /// the hello, the replays and the unacknowledged lines before any other line, and only then do held lines flow.
    private func reconnect() async -> ReconnectOutcome {
        let deadline = clock.now() + limits.reconnectWindow
        while clock.now() < deadline {
            switch await lookUp(before: deadline) {
            case .session(let session):
                session.send(.hello(identity.hello(resumed: true)))
                for frame in journal.resumeFrames() {
                    session.send(frame)
                }
                connected(to: session)
                resumeWaiters()
                return .session(session)
            case .failed(.unverified):
                return .unverified
            case .failed(.unavailable):
                do {
                    try await clock.sleep(for: limits.reconnectPause)
                } catch {
                    return .cancelled
                }
            case .timedOut:
                return .gaveUp
            case .cancelled:
                return .cancelled
            }
        }
        return .gaveUp
    }

    /// Runs file transfers one at a time. Every file call runs on the worker's queue, so a call that blocks (a stalled
    /// volume) never stops the pump relaying lines, and a read takes its next chunk only after the previous one left
    /// the process (3.2; CR-W12-67).
    private func pumpFiles() async -> RelayExit {
        for await request in fileRequests {
            switch request {
            case .stat(let transfer, let path):
                switch await files.stat(path) {
                case .found(let stat): sendToAgent(.fileStat(transfer: transfer, stat: stat))
                case .refused(let reason): sendToAgent(.fileRefused(transfer: transfer, reason: reason))
                }
            case .read(let transfer, let path, let expected, let maxBytes):
                await relayRead(transfer, path: path, expected: expected, maxBytes: maxBytes)
            }
        }
        return .finished
    }

    /// Streams one file a chunk at a time while the session that asked for it lasts.
    private func relayRead(_ transfer: TransferID, path: String, expected: FileStat, maxBytes: Int64) async {
        let asking = sessionNumber
        let reader: any RelayFileReader
        switch await files.open(path, expected: expected, maxBytes: maxBytes) {
        case .refused(let reason):
            sendToAgent(.fileRefused(transfer: transfer, reason: reason))
            return
        case .opened(let opened):
            reader = opened
        }
        defer { files.close(reader) }
        while !Task.isCancelled, isServing(asking) {
            switch await files.next(reader, chunkBytes: limits.chunkBytes) {
            case .chunk(let bytes):
                guard isServing(asking) else {
                    return
                }
                sendToAgent(.fileChunk(transfer: transfer, bytes: bytes))
                await drainSession()
            case .end(let size):
                sendToAgent(.fileEnd(transfer: transfer, size: size))
                return
            case .refused(let reason):
                sendToAgent(.fileRefused(transfer: transfer, reason: reason))
                return
            }
        }
    }

    /// Whether session `number` is still the connected one.
    private func isServing(_ number: Int) -> Bool {
        guard case .connected = link else {
            return false
        }
        return sessionNumber == number
    }

    /// Waits until the current session has sent everything queued on it.
    private func drainSession() async {
        if case .connected(let session) = link {
            await session.drained()
        }
    }

    /// Sends a frame on the current session; with none, the agent that asked is gone and the frame is dropped.
    private func sendToAgent(_ frame: BridgeFrame) {
        if case .connected(let session) = link {
            session.send(frame)
        }
    }

    /// Ends the pump: closes the session, stops the file worker and releases waiting readers.
    private func end() {
        if case .connected(let session) = link {
            session.close()
        }
        link = .ended
        fileQueue.finish()
        resumeWaiters()
    }

    /// Wakes every stdin reader waiting for room.
    private func resumeWaiters() {
        let waiting = waiters
        waiters = []
        for waiter in waiting {
            waiter.resume()
        }
    }

    /// The frame that carries an inbound event.
    private static func frame(for event: InboundEvent) -> BridgeFrame {
        switch event {
        case .chunk(let seq, let bytes): .lineChunk(seq: seq, bytes: bytes)
        case .end(let seq): .lineEnd(seq: seq)
        case .abandoned(let seq): .lineAbandoned(seq: seq)
        }
    }

    /// The fixed line for a failed lookup.
    private static func notice(for failure: RelayConnectFailure) -> BridgeNotice {
        switch failure {
        case .unavailable: .unavailable
        case .unverified: .unverified
        }
    }

    /// The newline byte.
    private static let newline = Data([0x0A])
}

/// The session state of a pump.
private enum Link {
    /// Before the first session.
    case starting
    /// A session is up.
    case connected(any RelaySession)
    /// The session dropped and a new one is being looked up.
    case reconnecting
    /// The pump ended.
    case ended
}

/// Whether stdout ends inside a line the agent is still sending.
private enum OutboundLine {
    /// Every line written so far ended with its newline.
    case betweenLines
    /// Part of a chunked line is on stdout.
    case partWritten
}

/// How one lookup raced against the window ended.
private enum Lookup: Sendable {
    /// A session.
    case session(any RelaySession)
    /// The upstream answered with a failure.
    case failed(RelayConnectFailure)
    /// The window ended before the lookup was answered.
    case timedOut
    /// The pump was cancelled.
    case cancelled
}

/// How a reconnect ended.
private enum ReconnectOutcome {
    /// A new session.
    case session(any RelaySession)
    /// The window passed with no agent.
    case gaveUp
    /// The new agent failed the bridge's requirement.
    case unverified
    /// The pump was cancelled.
    case cancelled
}

/// The fields every hello repeats.
private struct HelloFields: Sendable {
    /// The configured entry.
    let mode: RelayMode
    /// The bridge's parent.
    let parent: Int32
    /// The bridge's identity.
    let relay: RelayIdentity

    /// The hello of a first or resumed session.
    func hello(resumed: Bool) -> BridgeHello {
        BridgeHello(mode: mode, parent: parent, relay: relay, resumed: resumed)
    }
}
