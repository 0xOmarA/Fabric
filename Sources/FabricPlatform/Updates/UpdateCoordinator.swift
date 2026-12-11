package import Foundation
internal import Darwin
internal import FabricAccount
package import FabricCore

package enum UpdateRole: Hashable, Sendable {
    case app
    case worker
}

struct UpdateClock: Sendable {
    let wall: @Sendable () -> Date
    let jitter: @Sendable (ClosedRange<TimeInterval>) -> TimeInterval
    let uptime: @Sendable () -> TimeInterval
    let boot: [UInt8]?
    let sleep: @Sendable (Duration) async throws -> Void

    static func system(_ time: TimeSource) -> UpdateClock {
        let clock = OpenedClock.continuous(of: time)
        return UpdateClock(
            wall: { Date(timeIntervalSince1970: Double(time.mac.now().milliseconds) / 1_000) },
            jitter: { Double.random(in: $0) },
            uptime: { Double(MachineInstant.now().nanosecondsSinceBoot) / 1_000_000_000 },
            boot: (try? HostIdentity().bootSession())?.bytes,
            sleep: { try await clock.sleep(for: $0) })
    }
}

/// The composition can supply a validated delivery implementation. Discovery can run independently.
protocol UpdateDelivering: Sendable {
    func status(for offer: UpdateOffer) async -> UpdateStatus
    func advance(_ offer: UpdateOffer, role: UpdateRole, manual: Bool) async throws
    func reconcile() async
}

package actor UpdateCoordinator {
    private let store: UpdateDeviceStore
    private let lookup: any UpdateLookingUp
    private let installed: UpdateVersion
    private let architecture: UpdateArchitecture
    private let clock: UpdateClock
    private let canonical: URL
    private let mayCheck: Bool
    private let managed: Bool
    private let delivery: (any UpdateDelivering)?
    private let tickInterval: Duration
    private let sameRunningBuild: @Sendable () -> Bool
    private var work: Task<Void, Never>?
    private var workIsManual = false

    init(store: UpdateDeviceStore, lookup: any UpdateLookingUp, installed: UpdateVersion,
         architecture: UpdateArchitecture, clock: UpdateClock, canonical: URL, mayCheck: Bool,
         managed: Bool = false, delivery: (any UpdateDelivering)? = nil, tickInterval: Duration = .seconds(10),
         sameRunningBuild: @escaping @Sendable () -> Bool) {
        self.store = store
        self.lookup = lookup
        self.installed = installed
        self.architecture = architecture
        self.clock = clock
        self.canonical = canonical
        self.mayCheck = mayCheck
        self.managed = managed
        self.delivery = delivery
        self.tickInterval = tickInterval
        self.sameRunningBuild = sameRunningBuild
    }

    package nonisolated static func production(bundle: Bundle = .main, root: URL, time: TimeSource) -> UpdateCoordinator? {
        guard let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              let installed = UpdateVersion(version),
              let store = try? UpdateDeviceStore(root: root.appending(path: "Software Updates")) else { return nil }
        let reader = BundleBuildReader(bundle: bundle)
        let stamp = try? reader.runningBuild()
        let managed = UserDefaults.standard.objectIsForced(forKey: "DisableSoftwareUpdates") &&
            UserDefaults.standard.bool(forKey: "DisableSoftwareUpdates")
        let clock = UpdateClock.system(time)
        #if DEBUG
        if SuiteMark(bundle: bundle) == .suite("gui"), BuildIdentity.channel == .tests,
           let mode = SuiteUpdateMode(rawValue: ProcessInfo.processInfo.environment["FABRIC_SUITE_UPDATE_MODE"] ?? "") {
            return UpdateCoordinator(
                store: store, lookup: RehearsalReleaseSource(root: root, time: time), installed: installed, architecture: .hardware,
                clock: clock, canonical: bundle.bundleURL.standardizedFileURL, mayCheck: true, managed: mode == .managed,
                delivery: mode == .install ? SuiteUpdateOffer() : nil, sameRunningBuild: { true })
        }
        #endif
        return UpdateCoordinator(
            store: store, lookup: GitHubUpdateSource(now: clock.wall), installed: installed, architecture: .hardware,
            clock: clock, canonical: bundle.bundleURL.standardizedFileURL,
            mayCheck: Channel.real.contains { $0.bundleIdentifier == bundle.bundleIdentifier }, managed: managed,
            sameRunningBuild: { stamp != nil && (try? reader.diskBuild()) == stamp })
    }

    package nonisolated var supportsInstallation: Bool { mayCheck && !managed && delivery != nil }

    package func snapshot() async -> UpdateSnapshot {
        guard let state = try? store.locked({ (try store.preferences(), try store.observation()) }) else {
            return UpdateSnapshot(preferences: UpdatePreferences(), status: .failed(.needsRepair), lastSuccess: nil, offer: nil, managed: managed, canCheck: mayCheck, canInstall: false)
        }
        let (preferences, observation) = state
        let offered = observation.offer.flatMap { $0.version > installed ? $0 : nil }
        let status: UpdateStatus
        if managed {
            status = .failed(.managed)
        } else if !isCanonical(observation) {
            status = .failed(.anotherCopy)
        } else if observation.checking && (try? store.checkLock()) == nil {
            status = .checking
        } else if let problem = observation.problem {
            status = .failed(problem)
        } else if let offer = offered {
            if let delivery { status = await delivery.status(for: offer) } else { status = .available(offer) }
        } else if observation.lastSuccess == nil {
            status = .firstCheck
        } else {
            status = observation.ahead ? .ahead : .current
        }
        var snapshot = UpdateSnapshot(preferences: preferences, status: status, lastSuccess: observation.lastSuccess,
                                      offer: offered, managed: managed, canCheck: mayCheck, canInstall: delivery != nil)
        if let offered {
            snapshot.installRequested = observation.installOnce == offered.identity
            if let deferred = observation.deferred, deferred.identity == offered.identity {
                snapshot.deferred = deferred.until > clock.wall()
            }
        }
        return snapshot
    }

    /// Only sample rapidly during a transfer. Discovery and installation run on their own schedules.
    package func nextRailSnapshot(after status: UpdateStatus) async -> UpdateSnapshot? {
        let delay: Duration
        switch status {
        case .downloading: delay = .milliseconds(120)
        case .firstCheck, .current, .ahead: delay = .seconds(4)
        default: delay = .seconds(1)
        }
        do { try await clock.sleep(delay) } catch { return nil }
        return await snapshot()
    }

    package nonisolated func snapshots() -> AsyncStream<UpdateSnapshot> {
        AsyncStream(unfolding: { [self] in
            do { try await clock.sleep(.seconds(1)) }
            catch { return nil }
            return await snapshot()
        })
    }

    package func setChecks(_ enabled: Bool) async throws {
        try await setPreference { $0.setChecks(enabled) }
    }

    package func setInstalls(_ enabled: Bool) async throws {
        try await setPreference { $0.setInstalls(enabled) }
    }

    private func setPreference(_ change: (inout UpdatePreferences) -> Void) async throws {
        guard !managed else { throw UpdateProblem.managed }
        let changeResult = try store.locked {
            var preferences = try store.preferences()
            let before = preferences
            change(&preferences)
            guard preferences != before else { return (false, false) }
            try store.save(preferences)
            let observation = try store.observation()
            return (before.checks && !preferences.checks && observation.installOnce == nil,
                    before.installs && !preferences.installs)
        }
        if !workIsManual && changeResult.0 { work?.cancel() }
        if changeResult.1 { await reconcileDelivery() }
    }

    package func cancel(_ identity: UpdateOffer.Identity) async throws {
        try await deferOffer(identity, discard: true)
    }

    package func snooze(_ identity: UpdateOffer.Identity) async throws {
        try await deferOffer(identity, discard: false)
    }

    private func deferOffer(_ identity: UpdateOffer.Identity, discard: Bool) async throws {
        let deferred = try store.locked {
            var observation = try store.observation()
            guard observation.offer?.identity == identity else { return false }
            observation.installOnce = nil
            observation.deferred = .init(identity: identity, until: clock.wall().addingTimeInterval(86_400), discard: discard)
            try store.save(observation)
            return true
        }
        if deferred && discard {
            work?.cancel()
            await reconcileDelivery()
        }
    }

    private func reconcileDelivery() async {
        guard let delivery, let lock = try? store.checkLock() else { return }
        await delivery.reconcile()
        withExtendedLifetime(lock) {}
    }

    package func installOnce(_ identity: UpdateOffer.Identity) async throws {
        guard delivery != nil, !managed else { throw managed ? UpdateProblem.managed : UpdateProblem.couldNotVerify }
        try store.locked {
            var observation = try store.observation()
            guard isCanonical(observation), sameRunningBuild(), let offer = observation.offer, offer.identity == identity else {
                throw UpdateProblem.invalidRelease
            }
            observation.installOnce = identity
            observation.deferred = nil
            try store.save(observation)
        }
        await check(role: .app, manual: false)
    }

    /// Call from either role. The winner rereads the persisted deadline after taking the OS lock.
    package func tick(role: UpdateRole, workerRunning: Bool = false) async {
        guard role == .worker || !workerRunning else { return }
        await check(role: role, manual: false)
    }

    /// The caller owns this task. A wake rechecks the one persisted deadline instead of replaying elapsed intervals.
    package func schedule(
        role: UpdateRole, agentLock: URL? = nil, authorized: @escaping @Sendable () async -> Bool = { true }
    ) async {
        guard mayCheck, !managed else { return }
        while !Task.isCancelled {
            let workerRunning = agentLock.map { file in
                guard FileManager.default.fileExists(atPath: file.path) else { return false }
                do { return try UpdateFileLock.take(file, mode: .reading, wait: false, sharedInode: true) == nil }
                catch { return false }
            } ?? false
            if await authorized() { await tick(role: role, workerRunning: workerRunning) }
            do { try await clock.sleep(tickInterval) }
            catch { return }
        }
    }

    package func checkNow() async { await check(role: .app, manual: true) }

    /// The parent may still hold the check lock while handing off its staged candidate.
    func finishHandoff() async {
        await perform(role: .worker, manual: false, waitForParent: true)
    }

    private func check(role: UpdateRole, manual: Bool) async {
        guard mayCheck, !managed, sameRunningBuild() else { return }
        if let work {
            if manual { await work.value }
            return
        }
        let task = Activity.untracked.root("softwareUpdates.check") { await self.perform(role: role, manual: manual) }
        work = task
        workIsManual = manual
        await task.value
        work = nil
    }

    private func perform(role: UpdateRole, manual: Bool, waitForParent: Bool = false) async {
        guard let checkLock = await takeCheckLock(waitForParent: waitForParent) else { return }
        defer { withExtendedLifetime(checkLock) {} }
        do {
            let input = try begin(manual: manual)
            if let input { await fetch(input, manual: manual) }
            guard let delivery else { return }
            await delivery.reconcile()
            guard !Task.isCancelled else { return }
            let pending = try store.locked {
                let preferences = try store.preferences()
                let observation = try store.observation()
                guard isCanonical(observation), sameRunningBuild(), observation.problem == nil,
                      let offer = observation.offer else { return (nil as UpdateOffer?, false) }
                if observation.installOnce == offer.identity { return (offer, true) }
                guard preferences.checks, preferences.installs,
                      observation.deferred?.identity != offer.identity || observation.deferred?.until ?? .distantPast <= clock.wall() else {
                    return (nil, false)
                }
                return (offer, false)
            }
            if let offer = pending.0 { try await delivery.advance(offer, role: role, manual: pending.1) }
        } catch {
            await delivery?.reconcile()
        }
    }

    private func takeCheckLock(waitForParent: Bool) async -> UpdateFileLock? {
        let deadline = clock.uptime() + 3
        repeat {
            if let lock = try? store.checkLock() { return lock }
            guard waitForParent else { return nil }
            do { try await clock.sleep(.milliseconds(50)) }
            catch { return nil }
        } while clock.uptime() < deadline
        return nil
    }

    private struct Attempt {
        let cache: LatestResponse?
    }

    private func begin(manual: Bool) throws -> Attempt? {
        try store.locked {
            let preferences = try store.preferences()
            var observation = try store.observation()
            guard isCanonical(observation) else { return nil }
            let now = clock.wall()
            if observation.canonicalPath != canonical.path {
                observation.canonicalPath = canonical.path
                try store.save(observation)
            }
            if let offer = observation.offer, offer.version <= installed {
                observation.offer = nil
                observation.installOnce = nil
                observation.deferred = nil
                observation.ahead = offer.version < installed
                try store.save(observation)
            }
            guard manual || preferences.checks else { return nil }
            let dueIn = observation.timeUntilNext(clock)
            if observation.retryAfter != nil, let dueIn, dueIn > 0 { return nil }
            if !manual {
                if dueIn == nil || dueIn ?? 0 > 3900 || dueIn ?? 0 < -900 {
                    let jitter = clock.jitter(dueIn == nil ? 0...60 : 0...30)
                    observation.schedule(after: jitter, clock: clock)
                    try store.save(observation)
                    return nil
                }
                if dueIn ?? 0 > 0 { return nil }
            }
            observation.lastAttempt = now
            observation.checking = true
            try store.save(observation)
            return Attempt(cache: observation.cache)
        }
    }

    private func fetch(_ attempt: Attempt, manual: Bool) async {
        let result: Result<(LatestUpdate, LatestResponse), any Error>
        do {
            result = .success(try await lookup.latest(cached: attempt.cache, installed: installed, architecture: architecture))
        } catch {
            result = .failure(error)
        }
        try? store.locked {
            var observation = try store.observation()
            let preferences = try store.preferences()
            defer { try? store.save(observation) }
            guard !Task.isCancelled, manual || preferences.checks, sameRunningBuild(), isCanonical(observation) else {
                observation.checking = false
                return
            }
            switch result {
            case .success(let (latest, response)):
                observation.recordSuccess(latest, response: response, clock: clock)
            case .failure(let failure):
                observation.recordFailure(failure as? UpdateProblem ?? .network, clock: clock)
            }
        }
    }

    private func isCanonical(_ observation: UpdateObservation) -> Bool {
        guard let saved = observation.canonicalPath, saved != canonical.path else { return true }
        return !FileManager.default.fileExists(atPath: saved)
    }
}


#if DEBUG
/// Exercises the settings pane with the local rehearsal manifest and the suite's isolated preference store.
private enum SuiteUpdateMode: String {
    case discovery, install, managed
}

/// A presentation fixture for entering the install confirmation. Replacing a bundle belongs to the A-to-B rehearsal.
private struct SuiteUpdateOffer: UpdateDelivering {
    func status(for offer: UpdateOffer) async -> UpdateStatus { .available(offer) }
    func advance(_ offer: UpdateOffer, role: UpdateRole, manual: Bool) async throws { throw UpdateProblem.protectedLocation }
    func reconcile() async {}
}
#endif
