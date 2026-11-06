package import FabricCore
package import FabricStore
internal import os

/// Opens the UI from the headless role on a destination (PN 1.8.7), with one sequence for both paths, so it never
/// depends on how LaunchServices picks among processes that share a bundle identifier:
///
/// 1. append `activation_request(seq, url)` to `agent.sqlite` and post `activationRequested`;
/// 2. launch a fresh UI-role instance with `--activation <seq>` (`FreshInstanceLauncher`, FabricPlatform's
///    `ApplicationLauncher.openFreshInstance`, which also hands activation to the launched process and repeats the
///    hand-over while macOS still activates the headless role, F-PN18); it can never start the headless role,
///    which needs the agent argument (backbone 1.4.1);
/// 3. the launched process takes `app.lock` (cold path: it is the UI and navigates to the request) or finds it
///    held (warm path: an activator that yields to the running UI, posts `activationRequested` and exits);
/// 4. consumption is defined by the rows alone: the relay keeps a row for 30 s of awake time after appending it
///    and deletes every row at its start, so every row a UI can read is a click of the last 30 s.
///
/// The role-independent part lives here; the launcher is the platform's (PLAN W9.1, W10.1). The headless role's
/// reopen and open handlers relay through the same cold path (F-PN23).
///
/// ```swift
/// let relay = ActivationRelay(store: agentStore, signals: signals, launcher: launcher, time: time)
/// group.addTask { await relay.run() }
/// await relay.relay(.url(url))
/// ```
package actor ActivationRelay {
    /// How long an activation request is kept after it was appended.
    package static let retention: Duration = .seconds(30)

    /// `agent.sqlite`.
    private let store: AgentStatusStore
    /// Where `activationRequested` is posted.
    private let signals: any ProcessSignals
    /// Launches the UI role.
    private let launcher: any FreshInstanceLauncher
    /// The awake clock of the retention.
    private let awake: OpenedClock
    /// The requests appended by this process and when each expires.
    private var pending: [ActivationSequence: Duration] = [:]
    /// Woken by every append.
    private let appended = WakeSignal()

    /// A relay writing to `store`, posting to `signals`, launching through `launcher`, timing its retention on the
    /// suspending clock of `time`. Its waits are tracked waits of `time`'s activity, wherever the relay was built: a
    /// relay opened on the activity of the building task (untracked in a composition root) would leave its run busy
    /// while it waits for a retention, and a settle of the process's activity would never return.
    package init(store: AgentStatusStore, signals: any ProcessSignals, launcher: any FreshInstanceLauncher, time: TimeSource) {
        self.store = store
        self.signals = signals
        self.launcher = launcher
        awake = OpenedClock.suspending(of: time)
    }

    /// Deletes every request at start, then deletes each appended request 30 s of awake time after it was
    /// appended, until cancelled.
    package func run() async {
        do {
            try await store.deleteAllActivations()
        } catch {
            Log.platform.error("activation requests could not be cleared at start: \(String(describing: error), privacy: .public)")
        }
        while !Task.isCancelled {
            let generation = appended.generation
            await expire()
            let next = pending.values.min()
            await wait(since: generation, until: next)
        }
    }

    /// Relays one activation: appends its request (for a destination), posts the signal and launches the UI.
    package func relay(_ target: ActivationTarget) async {
        var sequence = ActivationLaunch.lastState
        if case .url(let url) = target {
            do {
                let seq = try await store.appendActivation(url)
                pending[seq] = awake.elapsed() + Self.retention
                appended.notify()
                sequence = .request(seq)
            } catch {
                Log.platform.error("an activation request could not be written: \(String(describing: error), privacy: .public)")
            }
            signals.post(.activationRequested)
        }
        switch await launcher.openFreshInstance(sequence) {
        case .launched:
            break
        case .failed(let code):
            Log.platform.error("the UI role could not be launched: \(code, privacy: .public)")
        }
    }

    /// Deletes the requests whose retention passed.
    private func expire() async {
        let now = awake.elapsed()
        for (seq, due) in pending where due <= now {
            do {
                try await store.deleteActivation(seq)
                pending[seq] = nil
            } catch {
                Log.platform.error("an activation request could not be deleted: \(String(describing: error), privacy: .public)")
                pending[seq] = now + Self.retention
            }
        }
    }

    /// Waits for an append after `generation`, or until the awake clock reads `reading`.
    private func wait(since generation: Int, until reading: Duration?) async {
        let appended = appended
        let awake = awake
        guard let reading else {
            await appended.wait(since: generation)
            return
        }
        _ = await awake.wait(until: ClockReading(sinceOrigin: reading), or: appended, since: generation)
    }
}

/// Launches a fresh UI-role instance of this bundle (FabricPlatform's `ApplicationLauncher.openFreshInstance`:
/// `NSWorkspace.openApplication` with `createsNewApplicationInstance`, `activates`, and the activation argument).
package protocol FreshInstanceLauncher: Sendable {
    /// Launches the UI role naming `activation`, and hands activation to it.
    func openFreshInstance(_ activation: ActivationLaunch) async -> LaunchOutcome
}

/// What the launched UI role opens.
package enum ActivationLaunch: Sendable, Equatable {
    /// The request with this sequence number (`--activation <seq>`).
    case request(ActivationSequence)
    /// Its last state (no request row).
    case lastState
}

/// How a launch ended.
package enum LaunchOutcome: Sendable, Equatable {
    /// The UI role started (or an activator was handed the request).
    case launched
    /// The launch failed with this OS code.
    case failed(code: Int)
}
