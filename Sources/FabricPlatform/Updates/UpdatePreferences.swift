package import Foundation

package struct UpdatePreferences: Codable, Equatable, Sendable {
    package private(set) var checks = true
    package private(set) var installs = false
    private(set) var generation: UInt64 = 0

    mutating func setChecks(_ enabled: Bool) {
        guard enabled != checks else { return }
        checks = enabled
        if !enabled { installs = false }
        generation += 1
    }

    mutating func setInstalls(_ enabled: Bool) {
        guard checks, enabled != installs else { return }
        installs = enabled
        generation += 1
    }
}

package enum UpdateStatus: Equatable, Sendable {
    case firstCheck
    case checking
    case current
    case ahead
    case available(UpdateOffer)
    case downloading(UpdateOffer, received: Int64)
    case verifying(UpdateOffer)
    case ready(UpdateOffer)
    case waiting(UpdateOffer, UpdateWait)
    case installing(UpdateOffer)
    case failed(UpdateProblem)
}

package enum UpdateWait: String, Codable, Equatable, Sendable {
    case activeSession
    case call
    case finishingWork
    case otherCopy
    case network
    case power
    case diskSpace
}

package struct UpdateSnapshot: Equatable, Sendable {
    package let preferences: UpdatePreferences
    package let status: UpdateStatus
    package let lastSuccess: Date?
    package let offer: UpdateOffer?
    package let managed: Bool
    package let canCheck: Bool
    package let canInstall: Bool
    package var deferred = false
    package var installRequested = false

    package init() {
        self.init(preferences: UpdatePreferences(), status: .firstCheck, lastSuccess: nil, offer: nil, managed: false, canCheck: false, canInstall: false)
    }

    init(preferences: UpdatePreferences, status: UpdateStatus, lastSuccess: Date?, offer: UpdateOffer?, managed: Bool, canCheck: Bool, canInstall: Bool) {
        self.preferences = preferences
        self.status = status
        self.lastSuccess = lastSuccess
        self.offer = offer
        self.managed = managed
        self.canCheck = canCheck
        self.canInstall = canInstall
    }
}

struct UpdateObservation: Codable, Sendable {
    private var next: Date?
    private var boot: [UInt8]?
    private var uptimeDeadline: TimeInterval?

    var lastAttempt: Date?
    var lastSuccess: Date?
    var retryAfter: Date?
    var failures = 0
    var cache: LatestResponse?
    var offer: UpdateOffer?
    var ahead = false
    var problem: UpdateProblem?
    var checking = false
    var deferred: Deferral?
    var installOnce: UpdateOffer.Identity?
    var canonicalPath: String?

    struct Deferral: Codable, Sendable {
        let identity: UpdateOffer.Identity
        let until: Date
        let discard: Bool
    }

    mutating func schedule(after delay: TimeInterval, clock: UpdateClock) {
        next = clock.wall().addingTimeInterval(delay)
        boot = clock.boot
        uptimeDeadline = clock.uptime() + delay
    }

    func timeUntilNext(_ clock: UpdateClock) -> TimeInterval? {
        if let boot, boot == clock.boot, let uptimeDeadline { return uptimeDeadline - clock.uptime() }
        return next?.timeIntervalSince(clock.wall())
    }

    mutating func recordSuccess(_ update: LatestUpdate, response: LatestResponse, clock: UpdateClock) {
        if offer?.identity != update.offer?.identity { installOnce = nil }
        offer = update.offer
        ahead = update == .ahead
        cache = response
        lastSuccess = clock.wall()
        retryAfter = nil
        failures = 0
        problem = nil
        checking = false
        schedule(after: 3600 + clock.jitter(-300...300), clock: clock)
    }

    mutating func recordFailure(_ problem: UpdateProblem, clock: UpdateClock) {
        self.problem = problem
        checking = false
        retryAfter = nil
        switch problem {
        case .rateLimited(let deadline):
            let delay = max(1, deadline.timeIntervalSince(clock.wall()))
            retryAfter = clock.wall().addingTimeInterval(delay)
            schedule(after: delay, clock: clock)
        case .network, .unavailable:
            let retries: [TimeInterval] = [300, 900, 1800, 3600]
            let delay = retries[min(failures, retries.count - 1)]
            failures = min(failures + 1, retries.count)
            schedule(after: delay + clock.jitter(0...30), clock: clock)
        default:
            schedule(after: 3600 + clock.jitter(-300...300), clock: clock)
        }
    }
}

struct UpdateDeviceStore: Sendable {
    let root: URL

    init(root: URL) throws {
        try UpdateFiles.makePrivateDirectory(root, intermediates: true)
        self.root = root
    }

    private var preferencesFile: URL { root.appending(path: "preferences.json") }
    private var observationFile: URL { root.appending(path: "observation.json") }

    func locked<T>(_ work: () throws -> T) throws -> T {
        guard let lock = try UpdateFileLock.take(root.appending(path: "state.lock"), mode: .writing, wait: true) else {
            throw UpdateProblem.busy
        }
        return try withExtendedLifetime(lock, work)
    }

    func checkLock() throws -> UpdateFileLock? {
        try UpdateFileLock.take(root.appending(path: "check.lock"), mode: .writing, wait: false)
    }

    func preferences() throws -> UpdatePreferences {
        try UpdateFiles.read(preferencesFile, as: UpdatePreferences.self) ?? UpdatePreferences()
    }

    func observation() throws -> UpdateObservation {
        try UpdateFiles.read(observationFile, as: UpdateObservation.self) ?? UpdateObservation()
    }

    func save(_ preferences: UpdatePreferences) throws { try UpdateFiles.write(preferences, to: preferencesFile) }
    func save(_ observation: UpdateObservation) throws { try UpdateFiles.write(observation, to: observationFile) }
}
