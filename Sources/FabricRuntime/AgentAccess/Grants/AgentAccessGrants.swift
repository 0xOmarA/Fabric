package import FabricCore
package import FabricStore
package import FabricSync
internal import Synchronization
internal import os

/// Whether a room resolves as visible to a grant (agent access 4.10): the account store's room facts under the grant's
/// "Include encrypted conversations". The agent's composition backs it with `RoomFactsRepository` (W12.7e); the tests
/// back it in memory.
package protocol GrantRoomVisibility: Sendable {
    /// Whether `room` on `account` is visible under `encrypted`.
    func visible(_ room: RoomId, on account: AccountKey, encrypted: EncryptedConversations) async -> Bool
}

/// The grants in effect, as both roles read them (agent access 4.3, 4.6): the registry's `agent_access` module checked
/// against the grant anchor and opened under each account's key, re-read only when the module generation (or the agent
/// access preference) moved, so a request costs one indexed read. Only a settled reading is kept (access off, or every
/// grant verified with its account's key read); any other is read again at the next request.
///
/// It backs the interfaces other packages declared: the allow check's `StepGrantReading`, the step runner's
/// `StepAnswerReading` (only an answer whose MAC verifies under the account's control key), `ParkedAgentWork`'s
/// `AgentClientDirectory` and `AgentGrantCoverage`, and the arrival journal's `AgentGrantPresence`. The composition
/// calls `noteChanged()` on every `agentAccessChanged` (W12.7e wires it), which forces a re-read and wakes the
/// streams `changes()` handed out.
///
/// ```swift
/// let grants = AgentAccessGrants(registry: registry, anchor: anchor, sealing: custodian, rooms: rooms)
/// if case .verified(let set) = await grants.current() { serve(set) }
/// ```
package actor AgentAccessGrants: StepGrantReading, StepAnswerReading, AgentClientDirectory, AgentGrantCoverage, AgentGrantPresence {
    /// The module.
    private let registry: AgentAccessRegistry
    /// The anchor.
    private let anchor: any GrantAnchorReading
    /// The accounts' keys.
    private let sealing: any AccountSealingSource
    /// Room visibility under a grant.
    private let rooms: any GrantRoomVisibility
    /// The last reading and the stamp it was read at.
    private var cached: CachedReading?
    /// The streams `changes()` handed out.
    private let watchers = ChangeWatchers()
    /// How many times the module was read in full, for the one-read-per-request check.
    package private(set) var fullReads = 0

    /// A reader over `registry`, `anchor`, the accounts' keys and the room facts.
    package init(registry: AgentAccessRegistry, anchor: any GrantAnchorReading, sealing: any AccountSealingSource, rooms: any GrantRoomVisibility) {
        self.registry = registry
        self.anchor = anchor
        self.sealing = sealing
        self.rooms = rooms
    }

    /// The grant set in effect now.
    package func current() async -> GrantSetReading {
        let stamp: ReadingStamp
        do {
            stamp = ReadingStamp(generation: try await registry.generation(), preference: try await registry.accessPreference())
        } catch {
            Log.agentAccess.error("the agent-access registry module could not be read: \(cases: error)")
            return .registryUnreadable
        }
        if let cached, cached.stamp == stamp {
            return cached.reading
        }
        let reading = await read(at: stamp)
        cached = Self.settled(reading) ? CachedReading(stamp: stamp, reading: reading) : nil
        return reading
    }

    /// Whether `reading` can be kept until the module generation or the preference moves: agent access turned off, or
    /// a verified set with every account's key read. A reading that depends on something that changes without moving
    /// the generation (the registry unreadable, the anchor item unreadable while the Keychain is locked, an account's
    /// key locked, an anchor that did not authenticate while the app may be between its writes) is read again at the
    /// next request, so unlocking the Keychain or a key restores the grants at once.
    private static func settled(_ reading: GrantSetReading) -> Bool {
        switch reading {
        case .accessOff: true
        case .verified(let set): set.keyUnavailable.isEmpty
        case .registryUnreadable, .anchorUnverified: false
        }
    }

    /// Forgets the cached reading and wakes every `changes()` stream: the composition calls it on `agentAccessChanged`,
    /// since a re-anchor alone does not move the module generation.
    package func noteChanged() {
        cached = nil
        watchers.wake()
    }

    /// A coalesced wakeup at every change from now on.
    package nonisolated func changes() -> TrackedStream<Void> {
        watchers.add()
    }

    // MARK: - StepGrantReading

    /// The client's current grant on the account (4.6).
    package func grant(of client: ClientKey, on account: AccountKey) async -> StepGrantLookup {
        switch await current() {
        case .accessOff: return .accessOff
        case .registryUnreadable, .anchorUnverified: return .anchorUnverified
        case .verified(let set):
            guard let grant = set.grant(of: client, on: account) else {
                return .notGranted
            }
            return .granted(StepGrantView(scope: grant.body.scope, consentedClasses: grant.body.consentedClasses, generation: grant.generation))
        }
    }

    /// Whether `room` resolves as visible to the client's current grant on the account (4.10).
    package func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool {
        guard case .verified(let set) = await current(), let grant = set.grant(of: client, on: account) else {
            return false
        }
        return await rooms.visible(room, on: account, encrypted: grant.body.options.encrypted)
    }

    // MARK: - StepAnswerReading

    /// The newest answer to the step row `terms` describe whose MAC verifies under its account's control key over
    /// those terms; an answer with a missing or wrong MAC, or one recorded for another row of the same step id (other
    /// arguments, another lapse, another program or tool), is never returned (4.7).
    package func answer(to terms: StepAnswerTerms) async throws(StoreFailure) -> StepAnswer? {
        let keys = AccessKeyring(account: terms.account, source: sealing)
        for request in try await registry.stepAnswers(terms.step) {
            guard case .stepAnswer(let answered, let answer) = request.action, answered == terms.step else {
                continue
            }
            if request.verifiesAnswer(to: terms, under: keys) {
                return answer
            }
            Log.agentAccess.notice("a step answer does not cover this step's terms; it is ignored")
        }
        return nil
    }

    // MARK: - AgentClientDirectory, AgentGrantCoverage

    /// The display of `client` from its verified row.
    package func display(of client: ClientKey) async -> ClientDisplay {
        guard case .verified(let set) = await current(), let record = set.clients[client] else {
            return .unknownClient
        }
        return .verified(name: record.identity.displayName, icon: record.identity.iconPath.map(ClientIcon.file) ?? .generic)
    }

    /// Whether `client`'s grant still covers `account`.
    package func coverage(of client: ClientKey, account: AccountKey) async -> GrantCoverage {
        guard case .verified(let set) = await current(), set.grant(of: client, on: account) != nil else {
            return .changed
        }
        return .covered
    }

    // MARK: - AgentGrantPresence

    /// Recording while agent access is on and a grant row names `account` (8.2): a forged row can only switch the
    /// journal on, which grants nothing.
    package func journal(for account: AccountKey) async -> ArrivalRecordingState {
        do {
            return try await registry.arrivalRecording(for: account)
        } catch {
            return .off
        }
    }

    // MARK: - Private

    /// Reads the module in full and verifies it.
    private func read(at stamp: ReadingStamp) async -> GrantSetReading {
        guard stamp.preference == .on else {
            return .accessOff
        }
        fullReads += 1
        let snapshot: AccessRegistrySnapshot
        do {
            snapshot = try await registry.snapshot()
        } catch {
            return .registryUnreadable
        }
        let contents: Result<GrantAnchorContents, GrantAnchorFailure>
        do {
            contents = .success(try await anchor.contents())
        } catch {
            contents = .failure(error)
        }
        let reading = GrantVerifier.verify(snapshot, anchor: contents, sealing: sealing)
        if case .anchorUnverified = reading {
            Log.agentAccess.fault("the agent-access grant anchor did not authenticate the grant rows; every grant is refused")
        }
        return reading
    }
}

/// The wakeup streams of `AgentAccessGrants.changes()`, registered synchronously so a change right after the call is
/// never missed, and each dropped when its stream ends.
private final class ChangeWatchers: Sendable {
    /// The live continuations by number, and the next number.
    private let state = Mutex(WatcherTable())

    /// A new stream, registered before it is returned.
    func add() -> TrackedStream<Void> {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let number = state.withLock { table in
            let number = table.next
            table.next += 1
            table.live[number] = pair.continuation
            return number
        }
        pair.continuation.onTermination = { [weak self] _ in
            self?.state.withLock { table in
                table.live[number] = nil
            }
        }
        return pair.stream
    }

    /// Wakes every live stream.
    func wake() {
        for continuation in state.withLock({ Array($0.live.values) }) {
            continuation.yield(())
        }
    }
}

/// The watchers' table.
private struct WatcherTable: Sendable {
    /// The live continuations.
    var live: [Int: TrackedStream<Void>.Continuation] = [:]
    /// The next number.
    var next = 0
}

/// What a cached reading was read at.
private struct ReadingStamp: Sendable, Hashable {
    /// The module generation.
    let generation: Int64
    /// The agent access preference.
    let preference: AgentAccessPreference
}

/// A reading and its stamp.
private struct CachedReading: Sendable {
    /// The stamp.
    let stamp: ReadingStamp
    /// The reading.
    let reading: GrantSetReading
}
