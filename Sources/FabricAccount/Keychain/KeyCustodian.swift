package import FabricCore
internal import os

/// The one Keychain gateway (EI 1.6, E8): every call runs on its item's dedicated thread behind a deadline (K2)
/// and returns a typed answer that never collapses "unavailable" into "absent" (backbone 5.3, C6, C56, C99).
///
/// Writes are split into capabilities: `maintainer` (watermark mirror, consent-gated deletion), which every
/// process holds, and `SealingKeyCreator`, which only the app's login flow can construct, so no code path in the
/// agent can create or replace a sealing key (C6, attack R1-B8). At most one read per item is outstanding: a
/// caller arriving while one is pending joins it, so a pending dialog never stacks threads or dialogs, and a
/// read that answers after a caller's deadline is announced on `lateAnswers()` so waiting accounts retry.
///
/// ```swift
/// let custodian = KeyCustodian(backend: SystemKeychain(), namespace: .channel(BuildIdentity.channel), time: .system)
/// switch await custodian.readSealingItem(account, deadline: .background) {
/// case .present(let item): compareWithStore(item)
/// case .absent: showKeyMissing()
/// case .malformed: showKeyMissing()
/// case .unavailable(let reason): showWaitingForKey(reason)
/// case .cancelled: return
/// }
/// ```
package actor KeyCustodian {
    /// The service prefix of this process's items.
    package nonisolated let namespace: KeychainNamespace
    /// The blocking calls.
    private let backend: any KeychainBackend
    /// The clock deadlines are measured on.
    private let clock: OpenedClock
    /// The activity the deadline races are counted in.
    private let activity: Activity
    /// One serial lane per item.
    private var lanes: [KeychainItemName: KeychainItemLane] = [:]
    /// The read call of each item, outstanding or answered.
    private var reads: [KeychainItemName: KeychainCall<KeychainRead>] = [:]
    /// Each item's watermark-mirror jobs that may still be queued or running, so the owner's mirror can settle
    /// them before its lease ends (EI 1.7).
    private var mirrorWrites: [KeychainItemName: [WithdrawableJob]] = [:]
    /// Each account's in-memory key for its store's codec.
    private nonisolated let slots = SealingKeySlots()
    /// Late-answer announcements.
    private nonisolated let late = Broadcast<AccountKey>()

    /// A custodian over `backend`, naming items under `namespace`, with deadlines on `time.continuous`.
    package init(backend: any KeychainBackend, namespace: KeychainNamespace, time: TimeSource) {
        self.backend = backend
        self.namespace = namespace
        clock = .continuous(of: time)
        activity = time.activity
    }

    /// The maintenance capability every process gets (app and agent).
    package nonisolated var maintainer: SealingKeyMaintainer {
        SealingKeyMaintainer(custodian: self)
    }

    /// The `SealingKeyProvider` of `account`'s store; the same object on every call.
    package nonisolated func sealingKey(for account: AccountKey) -> AccountSealingKey {
        slots.slot(for: account)
    }

    /// The accounts whose outstanding read answered after some caller's deadline.
    package nonisolated func lateAnswers() -> TrackedStream<AccountKey> {
        late.subscribe()
    }

    /// Reads the sealing-key item of `account`, joining a read already outstanding for it.
    package func readSealingItem(_ account: AccountKey, deadline: KeychainDeadline) async -> SealingItemRead {
        let interval = Signposts.begin(.identityKeychain)
        defer { interval.end() }
        let call = outstandingRead(of: namespace.sealingKeyItem(account), account: account)
        switch await call.wait(within: deadline.limit, clock: clock, activity: activity) {
        case .answered(.found(let value)):
            switch SealingItem.decode(value) {
            case .decoded(let item): return .present(item)
            case .malformed(let defect): return .malformed(defect)
            }
        case .answered(.failed(let status)):
            switch status.outcome {
            case .itemNotFound:
                return .absent
            case .unavailable(let reason):
                Log.identity.notice("sealing key read unavailable: status \(status, privacy: .public)")
                return .unavailable(reason)
            case .success, .duplicateItem:
                return .unavailable(.transient(code: status.code))
            }
        case .deadlinePassed:
            Log.identity.notice("sealing key read still pending at its deadline; reported as interaction required")
            return .unavailable(.interactionRequired)
        case .cancelled:
            return .cancelled
        }
    }

    /// Runs `body` with the backend on `item`'s lane, after the item's earlier calls, and waits for its answer
    /// within `deadline`. A call past its deadline keeps running and is announced when it answers.
    func perform<Answer: Sendable>(
        on item: KeychainItemName, account: AccountKey, deadline: KeychainDeadline,
        _ body: @escaping @Sendable (any KeychainBackend) -> Answer
    ) async -> CallWait<Answer> {
        let interval = Signposts.begin(.identityKeychain)
        defer { interval.end() }
        let call = KeychainCall<Answer>(lateAnswer: { [late] in late.send(account) })
        let backend = backend
        lane(for: item).enqueue { call.answer(body(backend)) }
        return await call.wait(within: deadline.limit, clock: clock, activity: activity)
    }

    /// Runs the watermark mirror's `body` on `item`'s lane like `perform`, and keeps the job until
    /// `settleMirrorWrites(on:)` so a job that outlives its deadline is still accounted for when the lease ends.
    func performMirrorWrite<Answer: Sendable>(
        on item: KeychainItemName, account: AccountKey, deadline: KeychainDeadline,
        _ body: @escaping @Sendable (any KeychainBackend) -> Answer
    ) async -> CallWait<Answer> {
        let interval = Signposts.begin(.identityKeychain)
        defer { interval.end() }
        let call = KeychainCall<Answer>(lateAnswer: { [late] in late.send(account) })
        let job = WithdrawableJob()
        mirrorWrites[item] = (mirrorWrites[item] ?? []).filter(\.isOutstanding) + [job]
        let backend = backend
        lane(for: item).enqueue { job.run { call.answer(body(backend)) } }
        return await call.wait(within: deadline.limit, clock: clock, activity: activity)
    }

    /// Returns once no mirror job of `item` can touch it any more: queued ones are withdrawn and never run, so
    /// they never answer (the mirror settles only after its own wait ended, and any other caller still waiting
    /// gets its deadline's answer), and running ones are awaited.
    func settleMirrorWrites(on item: KeychainItemName) async {
        let jobs = mirrorWrites.removeValue(forKey: item) ?? []
        for job in jobs {
            await job.settle()
        }
    }

    /// The outstanding read of `item`, or a new one queued on its lane.
    private func outstandingRead(of item: KeychainItemName, account: AccountKey) -> KeychainCall<KeychainRead> {
        if let existing = reads[item], !existing.isAnswered {
            return existing
        }
        let call = KeychainCall<KeychainRead>(lateAnswer: { [late] in late.send(account) })
        reads[item] = call
        let backend = backend
        lane(for: item).enqueue { call.answer(backend.read(item)) }
        return call
    }

    /// The lane of `item`, created on first use.
    private func lane(for item: KeychainItemName) -> KeychainItemLane {
        if let existing = lanes[item] {
            return existing
        }
        let created = KeychainItemLane(threadName: "app.fabric.keychain")
        lanes[item] = created
        return created
    }
}

/// What reading an account's sealing-key item found (EI 1.6 OSStatus table, before the store comparison).
package enum SealingItemRead: Sendable {
    /// The item exists and has a known layout.
    case present(SealingItem)
    /// The keychain answered that no item exists (`errSecItemNotFound` only).
    case absent
    /// The item exists but is not an item of a layout this build knows; treated like a mismatch, never
    /// overwritten.
    case malformed(MalformedItem)
    /// The keychain could not answer now.
    case unavailable(Unavailability)
    /// The calling task was cancelled before the keychain answered; nothing was learnt, so the caller reports
    /// nothing about the key. The read stays outstanding and later callers join it.
    case cancelled
}
