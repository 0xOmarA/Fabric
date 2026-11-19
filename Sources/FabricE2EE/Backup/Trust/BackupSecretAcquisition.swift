package import FabricCore
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// Asks one verified own device at a time for the current backup key. The lease starts a new pass after the
/// acquisition version read. Trust changes can add recipients and a replacement version starts a fresh pass.
package actor BackupSecretAcquisition {
    /// The origin of the request transactions.
    private static let job = JobName("e2ee.acquireBackupSecret")
    /// Each device gets at most three attempts per version and lease.
    private static let pauses: [Duration] = [.seconds(5), .seconds(15), .seconds(45)]

    /// The Mac asking.
    private let own: OwnDevice
    /// The request outbox.
    private let requests: SecretRequests
    /// The fenced writer that records attempts.
    private let writer: FencedWriter
    /// Fresh snapshots of the backup and own-device trust.
    private let readers: ReaderPool
    /// The lease's change feed.
    private let feed: ChangeFeed
    /// The lease's time source.
    private let time: TimeSource
    /// The continuous clock for reply windows.
    private let clock: OpenedClock
    /// Wakes the acquisition after a commit changes its inputs.
    private let signal = WakeSignal()

    /// The backup being asked for.
    private var backup: BackupSecretRequest?
    /// Attempts per device, kept across trust updates in the lease.
    private var attempts: [DeviceId: Int] = [:]
    /// The end of the current device's reply window.
    private var due: ClockReading?

    /// One acquisition per member owner lease.
    package init(own: OwnDevice, creator: IntentCreator, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, time: TimeSource) {
        self.own = own
        requests = SecretRequests(device: own, creator: creator)
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.time = time
        clock = .continuous(of: time)
    }

    /// Wakes on version, private-key, trust and version-read intent changes, or when the reply window closes.
    package func run() async throws(StoreFailure) {
        let changes = feed.subscribe([.trust, .keyBackup, .outgoing])
        let end = await withTrackedTaskGroup(in: time.activity, of: StoreFailure?.self) { group in
            group.addTask("backupSecret.commits") {
                for await _ in changes.wakeups {
                    _ = changes.drain()
                    self.signal.notify()
                }
                return nil
            }
            group.addTask("backupSecret.acquire") { await self.runAttempts() }
            let failure = await group.next() ?? nil
            group.cancelAll()
            return failure
        }
        if let end {
            throw end
        }
    }

    /// Reads once per wake and waits until the next one.
    private func runAttempts() async -> StoreFailure? {
        while !Task.isCancelled {
            let generation = signal.generation
            let deadline: ClockReading?
            do {
                deadline = try await pass()
            } catch {
                return error
            }
            if let deadline {
                _ = await clock.wait(until: deadline, or: signal, since: generation)
            } else {
                await signal.wait(since: generation)
            }
        }
        return nil
    }

    /// Chooses the least-asked listed device, in device ID order on a tie. A new device can be tried after exhaustion.
    private func pass() async throws(StoreFailure) -> ClockReading? {
        let own = self.own
        let read = try await readers.read { snapshot throws(StoreFailure) -> BackupSecretTargets? in
            guard let backup = try BackupSecretRequest.needed(by: own, in: snapshot) else {
                return nil
            }
            let readingVersion = try IntentRecords.liveHolder(of: BackupVersionReads.key, in: snapshot) != nil
            return BackupSecretTargets(backup: backup, devices: try OwnTrustedDevices.others(of: own, in: snapshot), readingVersion: readingVersion)
        }.value

        let nextBackup = read?.backup
        if let nextBackup, nextBackup != backup {
            backup = nextBackup
            attempts.removeAll()
        } else if nextBackup != nil, let due, clock.now < due {
            return due
        }

        let targets = read.flatMap { $0.readingVersion ? nil : $0.devices } ?? []
        let next = targets.filter { attempts[$0, default: 0] < Self.pauses.count }.min {
            attempts[$0, default: 0] < attempts[$1, default: 0]
        }
        guard let nextBackup, let next else {
            if due != nil {
                _ = try await update(expected: nil, target: nil)
                due = nil
            }
            return nil
        }
        let attempt = attempts[next, default: 0]
        if try await update(expected: nextBackup, target: next) {
            attempts[next] = attempt + 1
            due = clock.now.advanced(by: Self.pauses[attempt])
        } else {
            due = nil
        }
        return due
    }

    /// Ends the earlier attempt and queues the next only if its version and device still qualify in the transaction.
    private func update(expected: BackupSecretRequest?, target: DeviceId?) async throws(StoreFailure) -> Bool {
        let own = self.own
        let requests = self.requests
        let now = ContinuousReading(time.continuous).now
        return try await writer.write(
            .job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)
        ) { txn throws(StoreFailure) in
            try SecretRequests.retireBackupRequest(in: &txn)
            guard let expected, let target, try BackupSecretRequest.needed(by: own, in: txn) == expected,
                try IntentRecords.liveHolder(of: BackupVersionReads.key, in: txn) == nil,
                try BackupSecretRequest.trustedTarget(target, own: own, in: txn) != nil
            else {
                return false
            }
            try requests.request(.megolmBackupV1, id: expected.nextID(), from: target, dependencies: [], in: &txn)
            return true
        }.value
    }
}

/// A single snapshot of the version and devices available to an attempt.
private struct BackupSecretTargets: Sendable {
    /// The current backup that needs a key.
    let backup: BackupSecretRequest
    /// The eligible recipients, in device ID order.
    let devices: [DeviceId]
    /// A version read is in flight.
    let readingVersion: Bool
}
