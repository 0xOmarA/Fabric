package import FabricCore
internal import os

/// The one notification permission of the bundle, read and requested for one process (PN 1.8.1).
///
/// It reads `notificationSettings()` at process start, before a reconciler pass that has first presents to add (at
/// most once per second), after any presenter error, on activation, on wake and in the 5-minute safety pass, and
/// publishes every change to its process's health model, where any state other than `authorized` is
/// `notificationsNotAuthorized` in both roles. It never caches a value beyond one pass.
///
/// While the permission is `notDetermined` it requests it, only while someone can answer the prompt:
///
/// | Role | When it requests |
/// |------|------------------|
/// | interface | after the first account is initialised, and at every activation that reads `notDetermined` |
/// | headless | once per process instance, at the first read of `notDetermined` while system-wide input is at most 5 minutes old |
///
/// A request can wait on an unanswered prompt indefinitely (F-PN20 leaves unverified what macOS does then), so it
/// never blocks a read or a pass: reads mark it due and `run()`, a child task of the process runtime, performs it and
/// reads again when it completes.
///
/// ```swift
/// let monitor = AuthorizationMonitor(presenter: presenter, role: .headless, presence: idle, time: .system, sink: health)
/// group.addTask { await monitor.run() }
/// let permission = await monitor.read(.processStart)
/// ```
package actor AuthorizationMonitor {
    /// The shortest interval between two reads before passes.
    package static let passReadInterval: Duration = .seconds(1)

    /// The presenter.
    private let presenter: any NotificationPresenter
    /// Which role this process plays.
    private let role: AuthorizationRole
    /// System-wide input idle time.
    private let presence: any InputIdleSource
    /// Awake time since the monitor started.
    private let awake: AwakeTimeline
    /// Where changes are published.
    private let sink: (any AuthorizationSink)?
    /// Due requests, consumed by `run()`; a tracked stream, so the loop parks as a tracked wait (backbone 3.7).
    private let requests: TrackedStream<Void>
    /// Feeds `requests`.
    private let requestFeed: TrackedStream<Void>.Continuation
    /// The last value read, and when.
    private var last: AuthorizationReading?
    /// Where this instance's request stands.
    private var request = RequestState.notRequested
    /// Whether a request waits to be performed.
    private var due = RequestDue.none
    /// Whether the system permission question is waiting for an answer.
    private var isRequesting = false
    /// First-run callers waiting for the answer to the one system question.
    private var onboardingWaiters: [Int: TrackedStream<AuthorizationRequestOutcome>.Continuation] = [:]
    /// Keys for waiting callers, so a closing account cancels only its own wait.
    private var nextOnboardingWaiter = 0

    /// A monitor over `presenter` for `role`, judging presence with `presence`, timing reads on `time`'s awake
    /// clock and publishing to `sink`.
    package init(
        presenter: any NotificationPresenter, role: AuthorizationRole, presence: any InputIdleSource, time: TimeSource, sink: (any AuthorizationSink)?
    ) {
        self.presenter = presenter
        self.role = role
        self.presence = presence
        self.sink = sink
        awake = AwakeTimeline(clock: time.suspending)
        /// The due-request signal `run()` reads, keeping one pending marking.
        let due = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        requests = due.stream
        requestFeed = due.continuation
    }

    /// Reads the permission for `trigger`, publishes a change, and marks a request due when the role's rule says so.
    /// Before a pass, a value read less than a second ago is reused.
    @discardableResult
    package func read(_ trigger: AuthorizationTrigger) async -> PresenterAuthorization {
        if case .beforeAdds = trigger, let last, awake.elapsed() - last.at < Self.passReadInterval {
            return last.value
        }
        let value = await presenter.authorization()
        await record(value)
        considerRequest(after: trigger, read: value)
        return value
    }

    /// The interface role's onboarding: the first account is initialised, so a `notDetermined` permission is
    /// requested now.
    package func onboardingCompleted() async {
        await read(.onboarding)
    }

    /// Requests permission through the existing monitor and waits until the system question is answered.
    package func answerOnboarding() async -> AuthorizationRequestOutcome {
        let value = await read(.safetyPass)
        switch last?.value ?? value {
        case .authorized: return .granted
        case .alertsOff, .denied: return .notGranted
        case .notDetermined: break
        }
        guard role == .interface else {
            return .failed
        }
        guard !Task.isCancelled else {
            return .abandoned
        }
        let id = nextOnboardingWaiter
        nextOnboardingWaiter += 1
        let answer = TrackedStream<AuthorizationRequestOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))
        onboardingWaiters[id] = answer.continuation
        considerRequest(after: .onboarding, read: .notDetermined)
        var iterator = answer.stream.makeAsyncIterator()
        let outcome = await iterator.next() ?? .abandoned
        onboardingWaiters[id] = nil
        return outcome
    }

    /// Performs due requests until the calling task is cancelled.
    package func run() async {
        for await _ in requests {
            guard !Task.isCancelled else {
                return
            }
            await performDueRequest()
        }
    }

    /// Performs the due request, if one is due, and reads the permission it left; `run()` calls it for every
    /// marking, and a caller that drives the monitor step by step calls it directly.
    package func performDueRequest() async {
        guard case .due = due, !isRequesting else {
            return
        }
        due = .none
        isRequesting = true
        let outcome = await performRequest()
        isRequesting = false
        let waiters = onboardingWaiters
        onboardingWaiters.removeAll()
        for waiter in waiters.values {
            waiter.yield(outcome)
            waiter.finish()
        }
    }

    /// How many requests this instance has made (diagnostics and tests).
    package var requestCount: Int {
        switch request {
        case .notRequested: 0
        case .requested(let count): count
        }
    }

    /// Performs one request and reads the result.
    private func performRequest() async -> AuthorizationRequestOutcome {
        request = .requested(requestCount + 1)
        let outcome = await presenter.requestAuthorization()
        switch outcome {
        case .granted, .notGranted: Log.notifications.notice("notification permission request answered")
        case .failed: Log.notifications.error("notification permission request failed")
        case .abandoned:
            // The process stops (the request's task was cancelled): nothing was answered and nothing more is read.
            Log.notifications.notice("notification permission request abandoned unanswered")
            return outcome
        }
        await record(await presenter.authorization())
        return outcome
    }

    /// Stores a reading and publishes it when it changed.
    private func record(_ value: PresenterAuthorization) async {
        let changed = last?.value != value
        last = AuthorizationReading(value: value, at: awake.elapsed())
        if changed {
            await sink?.authorizationChanged(value)
        }
    }

    /// Marks a request due when the permission is `notDetermined` and the role's rule allows one now.
    private func considerRequest(after trigger: AuthorizationTrigger, read value: PresenterAuthorization) {
        guard case .notDetermined = value, !isRequesting else {
            return
        }
        switch (role, trigger, request) {
        case (.interface, .activation, _), (.interface, .onboarding, _):
            due = .due
            requestFeed.yield(())
        case (.headless, _, .notRequested) where presence.idleNow() <= AttentionFacts.focusInputRecency:
            request = .requested(0)
            due = .due
            requestFeed.yield(())
        case (.interface, _, _), (.headless, _, _):
            return
        }
    }
}

/// Which role's request rule applies.
package enum AuthorizationRole: Sendable, Equatable {
    /// The UI role: requests at onboarding and at activations that read `notDetermined`.
    case interface
    /// The headless role: requests once per instance, while the user is present.
    case headless
}

/// Why the permission is read (PN 1.8.1 "Reading").
package enum AuthorizationTrigger: Sendable, Equatable {
    /// The process started.
    case processStart
    /// A reconciler pass is about to add first presents.
    case beforeAdds
    /// A presenter call failed.
    case presenterError
    /// The interface role was activated.
    case activation
    /// The machine woke.
    case wake
    /// The 5-minute safety pass.
    case safetyPass
    /// The interface role finished onboarding its first account.
    case onboarding
}

/// Where the monitor publishes the permission: the process's health model (`notificationsNotAuthorized` for every
/// value but `authorized`, PN 1.10.1).
package protocol AuthorizationSink: Sendable {
    /// The permission changed to `value`.
    func authorizationChanged(_ value: PresenterAuthorization) async
}

/// One reading.
private struct AuthorizationReading: Sendable {
    /// The value.
    let value: PresenterAuthorization
    /// The awake instant of the read.
    let at: Duration
}

/// Whether a marked request waits.
private enum RequestDue: Sendable {
    /// Nothing waits.
    case none
    /// A request waits for `performDueRequest()`.
    case due
}

/// Where this instance's request stands.
private enum RequestState: Sendable {
    /// None made or due.
    case notRequested
    /// Requests made (a headless due request counts from its marking).
    case requested(Int)
}
