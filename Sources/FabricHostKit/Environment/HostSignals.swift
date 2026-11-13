internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// The process signals between the hosts of one test root (backbone 2.5, F13): payload-free wakeups, over one of two
/// channels (`--signals`).
///
/// - `platform`: `DistributedNotificationCenter`, the channel the platform's signals use, so a commit, a yield request
///   or a registry change in one host wakes the others within milliseconds. Every post names the root it belongs to and
///   the posting process, so hosts of tests running at the same time never wake each other and a host never receives
///   its own posts.
/// - `relay`: each post is written as a `signal` event and the other hosts' signals arrive as `signal` control lines,
///   which the harness carries between the hosts of the root. A signal then reaches a host exactly when the test's
///   timeline delivers it, so cross-process causality is as deterministic as the test's steps (docs/TESTING.md 2).
///
/// Every post names the posting run by its `ProcessIdentity`, which the host's platform hands in (`HostPlatform`): a
/// host process's own, never read from `ProcessInfo` here. `LoopbackSignals` delivers a host's own posts locally on
/// either channel. A lost wakeup costs latency, never
/// correctness: receivers read the stores. A host started with `--ignore-yields true` drops the `yieldRequested`
/// signals it receives, so its owner never yields on request and only the requester's escalation ends its ownership
/// (PN-S34).
///
/// ```swift
/// let signals = LoopbackSignals(platform: HostSignals(root: paths, process: .current, yieldRequests: .handled, channel: .relay(output)))
/// ← {"event": "signal", "data": {"signal": "storeCommitted", "account": "…", "at": 812}}
/// → {"id": 9, "cmd": "signal", "args": {"signal": "yieldRequested", "account": "…"}}
/// ```
final class HostSignals: HostSignalPort {
    /// The one notification name of host signals.
    private static let name = Notification.Name("app.fabric.host.signal")

    /// The root's scope in every platform post.
    private let scope: String
    /// The posting run's pid, which tells a host's own platform posts from the others'.
    private let pid: Int32
    /// Where posts go and signals come from.
    private let channel: SignalChannel
    /// What the host does with the yield requests it receives.
    private let yieldRequests: YieldRequestHandling
    /// Signals other hosts posted.
    private let received = TrackedFanOut<ProcessSignal>(buffering: .bufferingNewest(256))

    /// Signals scoped to `paths`' root over `channel`, posted as `process`, handling yield requests as `yieldRequests`
    /// says. On the platform channel the observer stays registered for the life of the process (the host builds one
    /// `HostSignals` and keeps it until it exits), so its token is not kept; it only publishes into the tracked fan-out
    /// the runtime reads.
    init(root paths: FabricPaths, process: ProcessIdentity, yieldRequests: YieldRequestHandling, channel: SignalChannel) {
        scope = paths.root.standardizedFileURL.path(percentEncoded: false)
        pid = process.pid
        self.channel = channel
        self.yieldRequests = yieldRequests
        guard case .platform = channel else {
            return
        }
        let scope = scope
        let pid = pid
        let received = received
        _ = DistributedNotificationCenter.default().addObserver(forName: Self.name, object: nil, queue: nil) { notification in
            guard let text = notification.object as? String, let wire = SignalWire(text), wire.scope == scope, wire.pid != pid,
                Self.delivers(wire.signal, handling: yieldRequests)
            else {
                return
            }
            received.publish(wire.signal)
        }
    }

    /// Posts `signal` to every other host of the root: on the platform channel, or as a `signal` event.
    func post(_ signal: ProcessSignal) {
        switch channel {
        case .platform:
            DistributedNotificationCenter.default().postNotificationName(
                Self.name, object: SignalWire(scope: scope, pid: pid, signal: signal).text, userInfo: nil, deliverImmediately: true)
        case .relay(let output):
            output.event("signal", SignalCode.event(of: signal))
        }
    }

    /// Signals other hosts of the root posted after this call.
    func incoming() -> TrackedStream<ProcessSignal> {
        received.subscribe()
    }

    /// Delivers `signal`, which another host posted and the harness relayed (a `signal` line), as the platform channel
    /// delivers a post: `refused` when the host listens on the platform channel instead, `dropped` for a yield request
    /// this host ignores.
    func relayed(_ signal: ProcessSignal) -> RelayedSignal {
        guard case .relay = channel else {
            return .refused
        }
        guard Self.delivers(signal, handling: yieldRequests) else {
            return .dropped
        }
        received.publish(signal)
        return .delivered
    }

    /// Whether a received `signal` reaches this host's subscribers: every signal but a yield request a host that
    /// ignores them receives.
    private static func delivers(_ signal: ProcessSignal, handling: YieldRequestHandling) -> Bool {
        switch (signal, handling) {
        case (.yieldRequested, .ignored): false
        case (_, .handled), (_, .ignored): true
        }
    }
}

/// The channel of one host's signals.
enum SignalChannel: Sendable {
    /// `DistributedNotificationCenter`.
    case platform
    /// `signal` events on this output, and `signal` lines.
    case relay(HostOutput)
}

extension SignalChannelChoice {
    /// The channel this choice names, relaying through `output`.
    func channel(output: HostOutput) -> SignalChannel {
        switch self {
        case .platform: .platform
        case .relay: .relay(output)
        }
    }
}

/// What became of a relayed signal.
enum RelayedSignal: Sendable, Equatable {
    /// It reached the host's subscribers.
    case delivered
    /// The host ignores yield requests and dropped it.
    case dropped
    /// The host is on the platform channel, which takes no relayed signals.
    case refused
}

/// One signal as the notification's object carries it: `scope|pid|code|account`.
private struct SignalWire {
    /// The posting host's root.
    let scope: String
    /// The posting process.
    let pid: Int32
    /// The signal.
    let signal: ProcessSignal

    /// A wire value from its parts.
    init(scope: String, pid: Int32, signal: ProcessSignal) {
        self.scope = scope
        self.pid = pid
        self.signal = signal
    }

    /// Parses the object text; `nil` for anything a host did not post, or a code this build does not know (an older
    /// process ignores a signal it does not know, backbone 2.5).
    init?(_ text: String) {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let pid = Int32(parts[1]), let signal = SignalCode.signal(code: parts[2], account: try? AccountKey(parts[3])) else {
            return nil
        }
        scope = parts[0]
        self.pid = pid
        self.signal = signal
    }

    /// The object text.
    var text: String {
        [scope, String(pid), SignalCode.code(of: signal), SignalCode.account(of: signal)?.rawValue ?? ""].joined(separator: "|")
    }
}

/// The names of the signals on both channels: the code of each `ProcessSignal` case and the account it names.
enum SignalCode {
    /// The `signal` event of `signal`: its code, and its account when it names one.
    static func event(of signal: ProcessSignal) -> JSONObject {
        var data = JSONObject(members: [JSONObject.Member(key: "signal", value: .string(code(of: signal)))])
        if let account = account(of: signal) {
            data["account"] = .string(account.rawValue)
        }
        return data
    }

    /// The code of a signal.
    static func code(of signal: ProcessSignal) -> String {
        switch signal {
        case .storeCommitted: "storeCommitted"
        case .commandsSubmitted: "commandsSubmitted"
        case .yieldRequested: "yieldRequested"
        case .ownershipReleased: "ownershipReleased"
        case .accountsChanged: "accountsChanged"
        case .agentStatusChanged: "agentStatusChanged"
        case .activationRequested: "activationRequested"
        case .sealingAccessRequested: "sealingAccessRequested"
        case .logExportRequested: "logExportRequested"
        case .agentAccessChanged: "agentAccessChanged"
        case .logExportWritten: "logExportWritten"
        case .quitRequested: "quitRequested"
        }
    }

    /// The account a signal names; none for the signals about the whole root.
    static func account(of signal: ProcessSignal) -> AccountKey? {
        switch signal {
        case .storeCommitted(let account), .commandsSubmitted(let account), .yieldRequested(let account), .ownershipReleased(let account),
            .sealingAccessRequested(let account):
            account
        case .accountsChanged, .agentStatusChanged, .activationRequested, .logExportRequested, .agentAccessChanged, .logExportWritten, .quitRequested:
            nil
        }
    }

    /// The signal of a code and account; `nil` for a code this build does not know, or a signal that names an account
    /// without one (an older process ignores a signal it does not know, backbone 2.5).
    static func signal(code: String, account: AccountKey?) -> ProcessSignal? {
        switch code {
        case "storeCommitted": return account.map(ProcessSignal.storeCommitted)
        case "commandsSubmitted": return account.map(ProcessSignal.commandsSubmitted)
        case "yieldRequested": return account.map(ProcessSignal.yieldRequested)
        case "ownershipReleased": return account.map(ProcessSignal.ownershipReleased)
        case "accountsChanged": return .accountsChanged
        case "agentStatusChanged": return .agentStatusChanged
        case "activationRequested": return .activationRequested
        case "sealingAccessRequested": return account.map(ProcessSignal.sealingAccessRequested)
        case "logExportRequested": return .logExportRequested
        case "agentAccessChanged": return .agentAccessChanged
        case "logExportWritten": return .logExportWritten
        case "quitRequested": return .quitRequested
        default: return nil
        }
    }
}
