internal import FabricAccount
package import FabricCore
internal import FabricJSON
package import FabricRuntime
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// The production command side of agent access (agent access 6.1, 6.3; CR-W12-106): each account's inbox submitter
/// through `ProcessAccess.submitter(for:)`, what committed data says about a command (`OperationStatusReader` over the
/// account's readers and inbox), and the account's change wakeups from `AccountChangeRelays`, whoever owns the account.
///
/// A command's kind, origin and payload come from its inbox row while it waits there, then from what the importer kept:
/// the intent's envelope while the intent lives, and `AgentCommands`' payload and origin always, so a command whose
/// intent the engine deleted, or that was withdrawn before import, still answers its own client after an agent
/// restart (CR-W12-109). The inbox is read before the store (`CommandNaming`), so an import that runs between the two
/// reads never hides a command from both. `naming` is `CommandNaming.direct` in production; a test passes one that
/// lands an import right after the lookup's first read.
///
/// ```swift
/// let source = ProcessOperationsSource(access: access, kinds: try AgentAccessKinds.table(), relays: relays)
/// let account = try await source.operations(for: key)
/// let receipt = try await account.submit(command)
/// ```
package final class ProcessOperationsSource: OperationsSource, DemandOperationsSource {
    /// The process's accounts (the send notices read the sent room through it).
    let access: ProcessAccess
    /// The registered kinds.
    private let kinds: RegisteredKinds
    /// The accounts' change wakeups.
    private let relays: AccountChangeRelays
    /// The order of a lookup's two reads of a command's naming.
    private let naming: CommandNaming
    /// The inboxes this process opened for reading, by account.
    private let inboxes = Mutex<[AccountKey: InboxWriter]>([:])

    /// The command side over `access`, reading statuses with `kinds`, woken by `relays`, naming commands with `naming`.
    package init(access: ProcessAccess, kinds: RegisteredKinds, relays: AccountChangeRelays, naming: CommandNaming = .direct) {
        self.access = access
        self.kinds = kinds
        self.relays = relays
        self.naming = naming
    }

    /// The command side of `account`; an account the registry does not hold is `account_not_found`.
    package func operations(for account: AccountKey) async throws(ToolError) -> any AccountOperations {
        let registered: Bool
        do throws(RegistryFailure) {
            registered = try await access.registry.accounts().contains { $0.key == account }
        } catch {
            throw .accountUnavailable(.storage)
        }
        guard registered else {
            throw .accountNotFound
        }
        return ProcessAccountOperations(account: account, source: self)
    }

    /// The statuses of `account`'s agent-origin operations that are not final (2.4's operation rule): `queued` for each
    /// agent command still in the inbox, which no intent stands for yet, and each live intent's registered status. A
    /// command queued behind a held lane, with delivery off and its call's window over, so keeps its account demanded
    /// until an episode imports it.
    package func statuses(of account: AccountKey) async throws(StoreFailure) -> [KindStatus] {
        guard case .readers = await access.readers(for: account) else {
            return []
        }
        let live = try await liveOperations(of: account)
        let imported = Set(live.map(\.command))
        var queued: [KindStatus] = []
        try await Self.walk(try await inbox(of: account)) { row, envelope in
            if case .agentAccess = envelope.origin, !imported.contains(row.id) {
                queued.append(.queued)
            }
            return .next
        }
        return queued + live.map(\.status)
    }

    /// The live intents of `account`'s agent-origin operations with their registered statuses; none when the store
    /// cannot be opened now.
    func liveOperations(of account: AccountKey) async throws(StoreFailure) -> [AgentOperation] {
        guard case .readers(let readers) = await access.readers(for: account) else {
            return []
        }
        let kinds = kinds
        return try await readers.read { snapshot throws(StoreFailure) in try kinds.agentOperations(in: snapshot) }.value
    }

    /// A wakeup at every commit of `account`'s store or inbox, from now on.
    package func changes(of account: AccountKey) -> TrackedStream<Void> {
        relays.wakeups(of: account)
    }

    /// Submits `command` to `account`'s inbox.
    fileprivate func submit(_ command: Command, to account: AccountKey) async throws(CommandSubmitFailure) -> CommandReceipt {
        guard case .submitter(let submitter) = await access.submitter(for: account) else {
            throw .sealingKeyUnavailable(.locked)
        }
        return try await submitter.submit(command)
    }

    /// What committed data says about `id` on `account` (the account operations' read and the send notices').
    func operation(_ id: CommandID, on account: AccountKey) async throws(StoreFailure) -> OperationLookupResult {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .sealingKeyUnavailable(.locked)
        }
        let inbox = try await inbox(of: account)
        let kinds = kinds
        let named = try await naming.named(
            inbox: { () async throws(StoreFailure) -> NamedCommand? in try await Self.queued(id, in: inbox) },
            store: { () async throws(StoreFailure) -> NamedCommand? in
                try await readers.read { snapshot throws(StoreFailure) in try StoredOperation.read(id, kinds: kinds, in: snapshot) }.value.named
            })
        guard let named else {
            return .unknown
        }
        switch try await OperationStatusReader(kinds: kinds).status(of: id, kind: named.kind, readers: readers, inbox: inbox) {
        case .found(let status): return .found(OperationRecord(command: id, kind: named.kind, origin: named.origin, payload: named.payload, status: status))
        case .unknown: return .unknown
        }
    }

    /// The inbox row of `id`, decoded, when the inbox still holds it.
    private static func queued(_ id: CommandID, in inbox: InboxWriter) async throws(StoreFailure) -> NamedCommand? {
        var found: NamedCommand?
        try await walk(inbox) { row, envelope in
            guard row.id == id else {
                return .next
            }
            found = NamedCommand(kind: CommandKindID(row.kind.rawValue), origin: envelope.origin, payload: try? envelope.payload.value())
            return .stop
        }
        return found
    }

    /// Hands every readable inbox row whose envelope decodes to `visit`, oldest first, until it answers `.stop`.
    private static func walk(
        _ inbox: InboxWriter, _ visit: (InboxRow, DecodedCommandEnvelope) -> InboxWalk
    ) async throws(StoreFailure) {
        var position = InboxPosition.oldest
        while true {
            let entries = try await inbox.entries(from: position, limit: 256)
            for entry in entries {
                guard case .readable(let row) = entry, let envelope = try? CommandEnvelope.decode(row.envelope) else {
                    continue
                }
                if case .stop = visit(row, envelope) {
                    return
                }
            }
            guard entries.count == 256, let last = entries.last else {
                return
            }
            switch last {
            case .readable(let row): position = .after(row.sequence)
            case .unreadable(let sequence, _, _): position = .after(sequence)
            }
        }
    }

    /// The inbox of `account` opened for reading by this process.
    private func inbox(of account: AccountKey) async throws(StoreFailure) -> InboxWriter {
        if let open = inboxes.withLock({ $0[account] }) {
            return open
        }
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.inbox
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "inbox module set: \(error)"))
        }
        let store = StoreLocation(root: access.paths, account: account)
        let opened = try await InboxWriter.open(store.paths, profile: access.connectionProfile, sealing: access.sealing(for: account), modules: modules)
        return inboxes.withLock { open in
            if let earlier = open[account] {
                return earlier
            }
            open[account] = opened
            return opened
        }
    }

    /// Closes the inbox this process opened for reading `account`'s commands, which is being logged out or was removed,
    /// so it keeps no descriptor on the account's files once they are wiped (`ProcessAccess.forget(_:)`).
    package func forget(_ account: AccountKey) {
        inboxes.withLock { $0[account] = nil }
    }

    /// A coalesced wakeup per commit of `account`.
    fileprivate func wakeups(of account: AccountKey) -> TrackedStream<Void> {
        relays.wakeups(of: account)
    }
}

/// One account's command side (agent access 6.3).
private struct ProcessAccountOperations: AccountOperations {
    /// The account.
    let account: AccountKey
    /// The process's command side.
    let source: ProcessOperationsSource

    /// Durably records `command`.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        try await source.submit(command, to: account)
    }

    /// What committed data says about `id`.
    func operation(_ id: CommandID) async throws(StoreFailure) -> OperationLookupResult {
        try await source.operation(id, on: account)
    }

    /// The store does not hold events for this one read yet: a sender-dependent class resolves to its `others` class
    /// (4.2), which is the stricter one.
    func sender(of event: EventId, in room: RoomId) async throws(StoreFailure) -> EventSender {
        .unknown
    }

    /// A wakeup at every commit.
    func changes() -> TrackedStream<Void> {
        source.wakeups(of: account)
    }
}

/// Whether an inbox walk goes on.
private enum InboxWalk {
    /// The next row.
    case next
    /// No more rows.
    case stop
}

/// A command's kind, origin and payload as its inbox row or the account store shows them.
struct NamedCommand: Sendable, Equatable {
    /// The kind.
    let kind: CommandKindID
    /// The origin: the sealed envelope's, the intent's envelope's or the kept command's.
    let origin: CommandOrigin
    /// The payload, when it parses and is kept.
    let payload: JSONValue?
}

/// Where a command's kind, origin and payload are read (agent access 6.3): its inbox row while the inbox holds it, else
/// what the account store kept. The inbox is read first: the importer commits a page's intents and kept payloads before
/// it deletes the page's inbox rows (`CommandImporter`), so a command the inbox read misses was imported before that
/// read and the store read after it finds it. Read the other way round, an import that ran between the two reads would
/// hide the command from both, and a pending send would read as gone.
///
/// `afterFirstRead` runs once the first read returned, whatever it found, and before the lookup decides: nothing in
/// production (`direct`); a test of `ProcessOperationsSource` lands an import there, which is the interleaving the
/// order exists for.
package struct CommandNaming: Sendable {
    /// The production lookup: nothing runs between its reads.
    package static let direct = CommandNaming(afterFirstRead: {})

    /// What runs right after the first read.
    private let afterFirstRead: @Sendable () async -> Void

    /// A lookup that runs `afterFirstRead` right after its first read.
    package init(afterFirstRead: @escaping @Sendable () async -> Void) {
        self.afterFirstRead = afterFirstRead
    }

    /// The inbox's naming of the command, else the store's; absent when neither names it.
    func named(
        inbox: () async throws(StoreFailure) -> NamedCommand?, store: () async throws(StoreFailure) -> NamedCommand?
    ) async throws(StoreFailure) -> NamedCommand? {
        let queued = try await inbox()
        await afterFirstRead()
        if let queued {
            return queued
        }
        return try await store()
    }
}

/// What the account store shows of a command once imported: its kind, its origin (the intent's envelope, else what
/// `AgentCommands` kept) and the payload `AgentCommands` kept, each absent when the store no longer shows it.
private struct StoredOperation: Sendable {
    /// The command kind.
    let kind: CommandKindID?
    /// The origin from the intent's envelope or the kept command.
    let origin: CommandOrigin?
    /// The kept payload.
    let payload: JSONValue?

    /// The command as the store names it: absent unless both its kind and its origin are shown.
    var named: NamedCommand? {
        guard let kind, let origin else {
            return nil
        }
        return NamedCommand(kind: kind, origin: origin, payload: payload)
    }

    /// Reads `id` in `snapshot`.
    static func read(_ id: CommandID, kinds: RegisteredKinds, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredOperation {
        var kind: CommandKindID?
        var payload: JSONValue?
        var origin: CommandOrigin?
        if case .found(let kept) = try AgentCommands.payload(of: id, in: snapshot) {
            kind = kept.kind
            payload = try? kept.payload.root.value()
            origin = kept.origin
        }
        let intent = IntentID(id)
        if case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) {
            kind = kind ?? kinds.commandKind(ofIntentKind: header.kind)
            if case .found(.command(let named)) = try IntentRecords.source(of: intent, in: snapshot) {
                origin = named
            }
        }
        return StoredOperation(kind: kind, origin: origin, payload: payload)
    }
}

/// Every account's change wakeups in agent access (agent access 2.1, 6.3, 8.4): one relay per account somebody listens
/// to, over `ProcessAccess.changes(of:)`, which carries every commit whoever owns the account. The relays run as children
/// of the server's task (`run(access:changed:)`), started when the first listener of an account asks; each listener
/// gets one coalesced wakeup at its relay's start (so a commit made before the relay read its starting position is
/// read again) and one per commit after. `changed` hears every commit too: the event hub's `journalChanged`.
///
/// ```swift
/// let relays = AccountChangeRelays()
/// group.addTask { await relays.run(access: access, activity: time.activity) { account in await server.journalChanged(account) } }
/// for await _ in relays.wakeups(of: key) { await reread() }
/// ```
package final class AccountChangeRelays: Sendable {
    /// The listeners and relays.
    private let state = Mutex(RelayState())
    /// The accounts whose relay should start.
    private let wanted: TrackedStreamPair<AccountKey>

    /// Relays that start nothing until `run` runs.
    package init() {
        wanted = TrackedStream.makeStream(of: AccountKey.self)
    }

    /// A stream with one wakeup now and one per commit of `account` from now on.
    package func wakeups(of account: AccountKey) -> TrackedStream<Void> {
        let pair = TrackedStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let start = state.withLock { state in state.listen(account, pair.continuation) }
        _ = pair.continuation.yield(())
        if start {
            _ = wanted.continuation.yield(account)
        }
        return pair.stream
    }

    /// Starts every relay asked for, until the calling task is cancelled; `changed` hears each commit. The relays'
    /// tasks are tracked in `activity`.
    package func run(access: ProcessAccess, activity: Activity, changed: @escaping @Sendable (AccountKey) async -> Void) async {
        await withTrackedDiscardingTaskGroup(in: activity) { group in
            for await account in wanted.stream {
                group.addTask("access.accountRelay") { await self.relay(account, access: access, activity: activity, changed: changed) }
            }
            group.cancelAll()
        }
    }

    /// Wakes every listener of `account`, dropping the ones that went away.
    private func wake(_ account: AccountKey) {
        state.withLock { $0.wake(account) }
    }

    /// Runs `account`'s relay: its change source and the fan-out of its commits.
    private func relay(_ account: AccountKey, access: ProcessAccess, activity: Activity, changed: @escaping @Sendable (AccountKey) async -> Void) async {
        let source = await access.changes(of: account)
        let subscription = source.feed.subscribeToEveryCommit()
        wake(account)
        await withTrackedTaskGroup(in: activity, of: Void.self) { group in
            group.addTask("access.accountRelay.source") { await source.run() }
            group.addTask("access.accountRelay.fanOut") {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    self.wake(account)
                    await changed(account)
                }
            }
            _ = await group.next()
            group.cancelAll()
        }
        // The source ends only when the process forgot the account (signed out or removed): its listeners' streams end
        // and its relay is forgotten, so nothing of the account stays running; a later listener starts a relay that
        // ends at once.
        state.withLock { $0.end(account) }
    }
}

/// The listeners of each account and which relays were asked for.
private struct RelayState: Sendable {
    /// The listeners by account.
    private var listeners: [AccountKey: [TrackedStream<Void>.Continuation]] = [:]
    /// The accounts whose relay was asked for.
    private var started: Set<AccountKey> = []

    /// Adds a listener of `account`; whether its relay must start.
    mutating func listen(_ account: AccountKey, _ continuation: TrackedStream<Void>.Continuation) -> Bool {
        listeners[account, default: []].append(continuation)
        return started.insert(account).inserted
    }

    /// Ends `account`'s relay: its listeners' streams finish and a later listener starts it again.
    mutating func end(_ account: AccountKey) {
        for continuation in listeners.removeValue(forKey: account) ?? [] {
            continuation.finish()
        }
        started.remove(account)
    }

    /// Wakes `account`'s listeners and drops the ones whose stream ended.
    mutating func wake(_ account: AccountKey) {
        listeners[account] = listeners[account, default: []].filter { continuation in
            if case .terminated = continuation.yield(()) {
                return false
            }
            return true
        }
    }
}
