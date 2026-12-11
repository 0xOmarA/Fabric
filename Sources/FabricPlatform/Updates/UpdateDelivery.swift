internal import Foundation
internal import Synchronization

/// Downloads and stages independently of role activity. A role hands off the exchange to a process that can
/// survive its termination. The handoff rereads the same persisted permission, offer, and candidate.
actor UpdateDelivery: UpdateDelivering {
    private let store: UpdateDeviceStore
    private let source: any UpdateLookingUp
    private let staging: UpdateStaging
    private let exchange: UpdateExchange
    private let fetcher: any UpdateFetching
    private let installed: UpdateVersion
    private let architecture: UpdateArchitecture
    private let clock: UpdateClock
    private let unmetered: @Sendable () -> Bool
    private let handoff: (@Sendable () throws -> Void)?
    private let transfer = Mutex(TransferProgress())
    private let downloads: URL
    private let candidateFile: URL
    private let failureFile: URL

    init(store: UpdateDeviceStore, source: any UpdateLookingUp, staging: UpdateStaging, exchange: UpdateExchange,
         fetcher: any UpdateFetching, installed: UpdateVersion, architecture: UpdateArchitecture, clock: UpdateClock,
         unmetered: @escaping @Sendable () -> Bool, handoff: (@Sendable () throws -> Void)? = nil) {
        self.store = store
        self.source = source
        self.staging = staging
        self.exchange = exchange
        self.fetcher = fetcher
        self.installed = installed
        self.architecture = architecture
        self.clock = clock
        self.unmetered = unmetered
        self.handoff = handoff
        downloads = store.root.appending(path: "Download")
        candidateFile = store.root.appending(path: "candidate.json")
        failureFile = store.root.appending(path: "delivery-failure.json")
    }

    func status(for offer: UpdateOffer) async -> UpdateStatus {
        if let journal = try? exchange.installation.journal(), journal.offer == offer.identity {
            switch journal.phase {
            case .draining: return .waiting(offer, .finishingWork)
            case .prepared, .exchanged, .rollingBack, .dataMayOpen: return .installing(offer)
            case .repair: return .failed(.needsRepair)
            case .finished, .aborted: break
            }
        }
        if let progress = transfer.withLock({ $0.identity == offer.identity ? $0.status : nil }) { return progress }
        if let failure = try? failure(for: offer) { return .failed(failure.problem) }
        if let candidate = try? candidate(), candidate.identity == offer.identity {
            if candidate.failures >= 2 { return .failed(.couldNotVerify) }
            if let wait = await exchange.runtime.state().blocker(manual: false) { return .waiting(offer, wait) }
            return .ready(offer)
        }
        // A background worker may own the transfer. Only count bytes for this release
        // while the updater holds the lease, never an abandoned resumable download.
        if let partial = try? UpdateFiles.read(downloads.appending(path: "partial.json"), as: PartialUpdate.self, limit: 4096),
           partial.identity == offer.identity,
           let size = try? downloads.appending(path: "installer.dmg").resourceValues(forKeys: [.fileSizeKey]).fileSize,
           (try? store.checkLock()) == nil {
            return size >= offer.identity.size ? .verifying(offer) : .downloading(offer, received: Int64(size))
        }
        if !unmetered(), (try? store.preferences().installs) == true { return .waiting(offer, .network) }
        return .available(offer)
    }

    func advance(_ offer: UpdateOffer, role: UpdateRole, manual: Bool) async throws {
        let permit = try store.locked {
            let preferences = try store.preferences()
            let observation = try store.observation()
            guard observation.offer?.identity == offer.identity,
                  manual ? observation.installOnce == offer.identity : preferences.checks && preferences.installs
            else { throw CancellationError() }
            return Permit(identity: offer.identity, generation: preferences.generation, manual: manual)
        }
        if let journal = try exchange.installation.journal(), journal.phase != .finished, journal.phase != .aborted {
            if let handoff { try handoff() } else { try await exchange.recover() }
            return
        }
        guard offer.version > installed else { return }
        if !manual, try failure(for: offer) != nil { return }
        if !manual && !unmetered() && (try? candidate()?.identity) != offer.identity { return }
        let ready: Candidate
        do {
            ready = try await readyCandidate(offer, permit: permit)
            if try failure(for: offer) != nil { try FileManager.default.removeItem(at: failureFile) }
        } catch {
            try recordFailure(error, permit: permit)
            throw error
        }
        guard ready.failures < 2 || manual else { throw UpdateProblem.couldNotVerify }
        guard await exchange.runtime.state().blocker(manual: manual) == nil else { return }
        if let handoff {
            try handoff()
            return
        }

        let fresh = Mutex<TimeInterval?>(nil)
        do {
            try await exchange.install(id: ready.stage, offer: offer, manual: manual, revalidate: {
                let authorizedAt = try await self.revalidate(offer)
                fresh.withLock { $0 = authorizedAt }
            }, commit: { journal, perform in
                try self.store.locked {
                    let now = self.clock.uptime()
                    guard let checked = fresh.withLock({ $0 }), now - checked <= 60,
                          journal.offer == permit.identity, try self.authorized(permit) else { throw CancellationError() }
                    try perform()
                }
            })
            try clear(ready, discardDownloads: true)
        } catch {
            if let journal = try? exchange.installation.journal(), journal.id == ready.stage, journal.phase == .aborted,
               error as? UpdateProblem == .couldNotVerify {
                var failed = ready
                failed.failures += 1
                try store.locked {
                    try UpdateFiles.write(failed, to: candidateFile)
                    var observation = try store.observation()
                    observation.installOnce = nil
                    try store.save(observation)
                }
            } else {
                try recordFailure(error, permit: permit)
            }
            throw error
        }
    }

    /// No network may reauthorize a withdrawn, changed or inaccessible offer.
    private func revalidate(_ offer: UpdateOffer) async throws -> TimeInterval {
        let cache = try store.locked { try store.observation().cache }
        let latest: LatestUpdate
        let representation: LatestResponse
        do {
            (latest, representation) = try await source.latest(cached: cache, installed: installed, architecture: architecture)
        } catch {
            try store.locked {
                var observation = try store.observation()
                observation.recordFailure(error as? UpdateProblem ?? .network, clock: clock)
                try store.save(observation)
            }
            throw error
        }
        let receivedAt = clock.uptime()
        try store.locked {
            var observation = try store.observation()
            observation.recordSuccess(latest, response: representation, clock: clock)
            try store.save(observation)
        }
        guard latest.offer?.identity == offer.identity else { throw UpdateProblem.invalidRelease }
        return receivedAt
    }

    private struct Permit: Sendable {
        let identity: UpdateOffer.Identity
        let generation: UInt64
        let manual: Bool
    }

    /// Caller holds the same lock used by preference writers. An acknowledged preference change wins before swap.
    nonisolated private func authorized(_ permit: Permit) throws -> Bool {
        let preferences = try store.preferences()
        let observation = try store.observation()
        guard !UpdateSession.managed, observation.offer?.identity == permit.identity else { return false }
        if permit.manual { return observation.installOnce == permit.identity }
        return preferences.generation == permit.generation && preferences.checks && preferences.installs &&
            (observation.deferred?.identity != permit.identity || observation.deferred?.until ?? .distantPast <= clock.wall())
    }

    private struct Candidate: Codable, Sendable {
        let identity: UpdateOffer.Identity
        let stage: UUID
        let automatic: Bool
        var failures = 0
    }

    private struct Failure: Codable {
        let identity: UpdateOffer.Identity
        let problem: UpdateProblem
        let retryAfter: Date?
    }

    private func failure(for offer: UpdateOffer) throws -> Failure? {
        guard let failure = try UpdateFiles.read(failureFile, as: Failure.self, limit: 4096), failure.identity == offer.identity,
              failure.retryAfter.map({ $0 > clock.wall() }) ?? true else { return nil }
        return failure
    }

    private func recordFailure(_ error: any Error, permit: Permit) throws {
        guard let problem = error as? UpdateProblem else { return }
        let retry: Date?
        switch problem {
        case .couldNotVerify, .incompatible, .protectedLocation, .moveToApplications, .needsRepair: retry = nil
        case .insufficientSpace, .invalidDownload: retry = clock.wall().addingTimeInterval(300)
        default: return
        }
        try store.locked {
            guard try authorized(permit) else { return }
            try UpdateFiles.write(Failure(identity: permit.identity, problem: problem, retryAfter: retry), to: failureFile)
            if permit.manual {
                var observation = try store.observation()
                observation.installOnce = nil
                try store.save(observation)
            }
        }
    }

    private struct TransferProgress {
        var identity: UpdateOffer.Identity?
        var status: UpdateStatus?
    }

    private func candidate() throws -> Candidate? {
        try UpdateFiles.read(candidateFile, as: Candidate.self, limit: 4096)
    }

    private func readyCandidate(_ offer: UpdateOffer, permit: Permit) async throws -> Candidate {
        if let existing = try candidate() {
            if existing.identity == offer.identity {
                if permit.manual, existing.automatic {
                    let manual = Candidate(identity: existing.identity, stage: existing.stage, automatic: false, failures: existing.failures)
                    try UpdateFiles.write(manual, to: candidateFile)
                    return manual
                }
                return existing
            }
            try clear(existing, discardDownloads: true)
        }
        try UpdateFiles.makePrivateDirectory(downloads)
        try staging.requireDownloadSpace(bytes: offer.identity.size, at: downloads)
        transfer.withLock { $0 = TransferProgress(identity: offer.identity, status: .downloading(offer, received: 0)) }
        defer { transfer.withLock { $0 = TransferProgress() } }
        let lastConsentRead = Mutex(clock.uptime())
        let image = try await fetcher.download(offer, into: downloads, manual: permit.manual) { [self] bytes in
            let now = self.clock.uptime()
            let reread = lastConsentRead.withLock { last in
                guard now - last >= 0.25 else { return false }
                last = now
                return true
            }
            if reread, try !self.store.locked({ try self.authorized(permit) }) { throw CancellationError() }
            self.transfer.withLock { $0.status = .downloading(offer, received: bytes) }
        }
        guard try store.locked({ try authorized(permit) }) else {
            try? FileManager.default.removeItem(at: downloads)
            throw CancellationError()
        }
        transfer.withLock { $0.status = .verifying(offer) }
        let stage = try await staging.stage(offer, image: image)
        let ready = Candidate(identity: offer.identity, stage: stage, automatic: !permit.manual)
        do {
            try store.locked {
                guard try authorized(permit) else { throw CancellationError() }
                try UpdateFiles.write(ready, to: candidateFile)
            }
        } catch {
            try? FileManager.default.removeItem(at: staging.installation.stageDirectory(stage))
            try? FileManager.default.removeItem(at: downloads)
            throw error
        }
        return ready
    }

    /// Reconcile under the check lease. Cancellation never removes a staged rollback or a manually authorized file.
    func reconcile() {
        do {
            let (preferences, observation) = try store.locked { (try store.preferences(), try store.observation()) }
            if let ready = try candidate() {
                let manual = observation.installOnce == ready.identity
                let discarded = observation.deferred?.identity == ready.identity && observation.deferred?.discard == true
                if observation.offer?.identity != ready.identity || discarded || (ready.automatic && !manual && !preferences.installs) {
                    try clear(ready, discardDownloads: true)
                }
            } else if let partial = try UpdateFiles.read(downloads.appending(path: "partial.json"), as: PartialUpdate.self, limit: 4096) {
                let manual = observation.installOnce == partial.identity
                let discarded = observation.deferred?.identity == partial.identity && observation.deferred?.discard == true
                if observation.offer?.identity != partial.identity || discarded || (!manual && !preferences.installs) ||
                    partial.modified < clock.wall().addingTimeInterval(-604_800) {
                    try FileManager.default.removeItem(at: downloads)
                }
            }
        } catch {
            // Leave files for the next pass if the journal or its permissions could not be validated.
        }
    }

    private func clear(_ ready: Candidate, discardDownloads: Bool) throws {
        let journal = try staging.installation.journal()
        if journal?.id == ready.stage, journal?.phase != .aborted && journal?.phase != .finished { return }
        let folder = staging.installation.stageDirectory(ready.stage)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        try FileManager.default.removeItem(at: candidateFile)
        if discardDownloads { try? FileManager.default.removeItem(at: downloads) }
    }

}
