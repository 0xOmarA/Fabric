package import FabricCore
package import FabricRuntime
package import FabricStore
internal import FabricWork
internal import os

/// Brings the activity log up to date with the operations calls started (agent access 11): a call that answered while
/// its operation was not finished is listed `in_progress` or, while the user's approval is awaited, `asked`; this actor
/// sets such a row to how the operation ended (Done, failed, cancelled, or not done because the user refused it,
/// nobody answered in time, or it was withdrawn), and when the user answered an ask it appends the answer, "Allowed by
/// you" or "Refused by you", as its own entry at the time it learned of it, naming the same app, action and
/// conversation. Each change is one transaction that applies only while the row still holds the outcome it was read
/// with, so an answer is entered once whichever pass sees it first.
///
/// The open rows are read once at the agent's start and then kept in memory: the recorder hands over each new one.
/// They are settled at every commit of their account's store or inbox (where a queued send ends), and at every change
/// of agent access (where an answer arrives); a step past its lapse is settled as timed out by the lookup itself.
///
/// ```swift
/// let settler = ActivitySettler(store: store, operations: gateway, changes: { operations.changes(of: $0) }, ...)
/// await settler.load()
/// await settler.follow(grantedAccounts)
/// ```
package actor ActivitySettler {
    /// The activity log.
    private let store: AgentStatusStore
    /// Where an operation's record is read.
    private let operations: any ActivityOperations
    /// A wakeup at every commit of an account's store or inbox.
    private let changes: @Sendable (AccountKey) -> TrackedStream<Void>
    /// The accounts' keys, for an answer's sealed detail.
    private let sealing: any AccountSealingSource
    /// Each account's homeserver clock, for an answer's time.
    private let clock: any AccessServerClock
    /// The app's refresh signal.
    private let signal: ActivitySignal
    /// The clock whose activity tracks the watches.
    private let time: TimeSource
    /// The rows still open, by seq.
    private var open: [Int64: OpenActivity] = [:]
    /// The watch of each followed account.
    private var watches: [AccountKey: Task<Void, Never>] = [:]

    /// A settler of `store`'s rows through `operations`.
    package init(
        store: AgentStatusStore, operations: any ActivityOperations, changes: @escaping @Sendable (AccountKey) -> TrackedStream<Void>,
        sealing: any AccountSealingSource, clock: any AccessServerClock, signal: ActivitySignal, time: TimeSource
    ) {
        self.store = store
        self.operations = operations
        self.changes = changes
        self.sealing = sealing
        self.clock = clock
        self.signal = signal
        self.time = time
    }

    /// Reads the rows left open by an earlier run, then settles them.
    package func load() async {
        do {
            for row in try await store.openActivity() {
                open[row.seq] = row
            }
        } catch {
            Log.agentAccess.error("the open activity rows could not be read: \(cases: error)")
            return
        }
        await settleAll()
    }

    /// A row the recorder just wrote open; settled at once, in case the operation ended between the answer and now.
    package func opened(_ row: OpenActivity) async {
        open[row.seq] = row
        if let account = row.account {
            await settle(account)
        }
    }

    /// Follows exactly `accounts`: a watch starts for each new one and stops for each that left.
    package func follow(_ accounts: Set<AccountKey>) {
        for (account, watch) in watches where !accounts.contains(account) {
            watch.cancel()
            watches[account] = nil
        }
        for account in accounts where watches[account] == nil {
            let stream = changes(account)
            watches[account] = time.activity.root("access.activity.settle") { [weak self] in
                for await _ in stream {
                    guard !Task.isCancelled else {
                        return
                    }
                    await self?.settle(account)
                }
            }
        }
    }

    /// Stops every watch.
    package func stop() {
        for watch in watches.values {
            watch.cancel()
        }
        watches = [:]
    }

    /// Settles every open row of every account.
    package func settleAll() async {
        for account in Set(open.values.compactMap(\.account)).sorted(by: { $0.rawValue < $1.rawValue }) {
            await settle(account)
        }
    }

    /// The rows still open, for tests.
    package var openCount: Int {
        open.count
    }

    /// Settles the open rows of `account`, oldest first.
    private func settle(_ account: AccountKey) async {
        var changed = false
        for row in open.values.filter({ $0.account == account }).sorted(by: { $0.seq < $1.seq }) {
            guard let client = row.client, let operation = row.operation, let held = row.outcome else {
                open[row.seq] = nil
                continue
            }
            let reading = await operations.reading(of: operation, on: account, client: client)
            guard case .found(let record) = reading else {
                if case .gone = reading {
                    open[row.seq] = nil
                }
                continue
            }
            let next = Self.outcome(of: record, held: held)
            guard next.outcome != held else {
                continue
            }
            let answer = next.answer.map { allowed in
                (allowed, ActivityRecord(client: client, account: account, tool: row.tool, outcome: .answer(allowed: allowed), operation: operation, at: nil))
            }
            do {
                if try await write(row, to: next.outcome, answer: answer?.1, account: account) {
                    changed = true
                }
            } catch {
                Log.agentAccess.error("an activity row could not be brought up to date: \(cases: error)")
                continue
            }
            if next.outcome == .inProgress || next.outcome == .asked {
                open[row.seq] = OpenActivity(
                    seq: row.seq, client: row.client, account: row.account, tool: row.tool, outcome: next.outcome, operation: row.operation, detail: row.detail)
            } else {
                open[row.seq] = nil
            }
        }
        if changed {
            await signal.changed()
        }
    }

    /// Writes `row`'s new outcome and the answer's entry, with the answer dated now and its detail resealed for its own
    /// seq from the row's.
    private func write(_ row: OpenActivity, to outcome: ActivityOutcome, answer: ActivityRecord?, account: AccountKey) async throws(StoreFailure) -> Bool {
        guard let held = row.outcome else {
            return false
        }
        guard let answer else {
            return try await store.settleActivity(row.seq, from: held, to: outcome, answer: nil)
        }
        var at: ServerInstant?
        if case .known(let now) = await clock.now(on: account) {
            at = now
        }
        let dated = ActivityRecord(client: answer.client, account: account, tool: answer.tool, outcome: answer.outcome, operation: answer.operation, at: at)
        let keys = AccessKeyring(account: account, source: sealing)
        let plaintext = row.detail.flatMap { try? keys.unseal($0, column: .activityDetail, rowKey: Array(String(row.seq).utf8)) }
        var sealer: (@Sendable (Int64) throws(StoreFailure) -> SealedBlob)?
        if let plaintext {
            sealer = { seq throws(StoreFailure) -> SealedBlob in
                try keys.seal(plaintext, column: .activityDetail, rowKey: Array(String(seq).utf8))
            }
        }
        return try await store.settleActivity(row.seq, from: held, to: outcome, answer: dated, detail: sealer)
    }

    /// The outcome a row that holds `held` takes from `record`, and the user's answer when the record shows the user
    /// just answered an ask (`true` allowed, `false` refused).
    static func outcome(of record: OperationRecord, held: ActivityOutcome) -> (outcome: ActivityOutcome, answer: Bool?) {
        let asked = held == .asked
        switch record.approval {
        case .waiting:
            return (held, nil)
        case .refused:
            return (.notDone(.refused), asked ? false : nil)
        case .timedOut:
            return (.notDone(.timedOut), nil)
        case .withdrawn:
            return (.notDone(.withdrawn), nil)
        case nil:
            let answer: Bool? = asked ? true : nil
            switch record.status {
            case .queued, .running, .waiting, .needsUser: return (.inProgress, answer)
            case .succeeded: return (.succeeded, answer)
            case .cancelled, .failed(.terminal(.cancelled)): return (.cancelled, answer)
            case .failed(let failure): return (.failed(code: OperationFailure(failure).code.rawValue), answer)
            }
        }
    }
}

/// What the settler reads of one operation.
package enum ActivityOperationReading: Sendable {
    /// The operation's record now.
    case found(OperationRecord)
    /// Nothing names it any more (forgotten, or another client's): the row stays as it is and is no longer followed.
    case gone
    /// It could not be read now (the account locked, a store error): tried again at the next change.
    case unreadable
}

/// Where the settler reads operations: the command gateway, which reads the inbox, the store and the steps.
package protocol ActivityOperations: Sendable {
    /// The record of `command` of `client` on `account`.
    func reading(of command: CommandID, on account: AccountKey, client: ClientKey) async -> ActivityOperationReading
}

extension CommandGateway: ActivityOperations {
    /// The caller's operation as `get_operation` reads it; `operation_not_found` is gone, any other error unreadable.
    package func reading(of command: CommandID, on account: AccountKey, client: ClientKey) async -> ActivityOperationReading {
        do {
            return .found(try await operation(command, account: account, client: client))
        } catch {
            if case .operationNotFound = error {
                return .gone
            }
            return .unreadable
        }
    }
}
