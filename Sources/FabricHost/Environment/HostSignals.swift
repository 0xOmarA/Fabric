internal import FabricCore
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// The process signals between the hosts of one test root (backbone 2.5, F13): payload-free wakeups over
/// `DistributedNotificationCenter`, the channel the platform's signals use, so a commit, a yield request or a
/// registry change in one host wakes the others within milliseconds.
///
/// Every post names the root it belongs to and the posting process, so hosts of tests running at the same time never
/// wake each other and a host never receives its own posts (`LoopbackSignals` delivers those locally). A lost wakeup
/// costs latency, never correctness: receivers read the stores. A host started with `--ignore-yields true` drops the
/// `yieldRequested` signals it receives, so its owner never yields on request and only the requester's escalation ends
/// its ownership (PN-S34).
///
/// ```swift
/// let signals = LoopbackSignals(platform: HostSignals(root: paths, yieldRequests: .handled))
/// ```
final class HostSignals: ProcessSignals {
    /// The one notification name of host signals.
    private static let name = Notification.Name("app.fabric.host.signal")

    /// The root's scope in every post.
    private let scope: String
    /// This process.
    private let pid = ProcessInfo.processInfo.processIdentifier
    /// Signals other hosts posted.
    private let received = TrackedFanOut<ProcessSignal>(buffering: .bufferingNewest(256))

    /// Signals scoped to `paths`' root, handling yield requests as `yieldRequests` says. The observer stays registered
    /// for the life of the process (the host builds one `HostSignals` and keeps it until it exits), so its token is not
    /// kept.
    init(root paths: FabricPaths, yieldRequests: YieldRequestHandling) {
        scope = paths.root.standardizedFileURL.path(percentEncoded: false)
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

    /// Posts `signal` to every other host of the root.
    func post(_ signal: ProcessSignal) {
        DistributedNotificationCenter.default().postNotificationName(
            Self.name, object: SignalWire(scope: scope, pid: pid, signal: signal).text, userInfo: nil, deliverImmediately: true)
    }

    /// Signals other hosts of the root posted after this call.
    func incoming() -> TrackedStream<ProcessSignal> {
        received.subscribe()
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
        guard parts.count == 4, let pid = Int32(parts[1]), let signal = Self.signal(code: parts[2], account: parts[3]) else {
            return nil
        }
        scope = parts[0]
        self.pid = pid
        self.signal = signal
    }

    /// The object text.
    var text: String {
        [scope, String(pid), Self.code(of: signal), Self.account(of: signal)].joined(separator: "|")
    }

    /// The code of a signal.
    private static func code(of signal: ProcessSignal) -> String {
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
        }
    }

    /// The account text of a signal, empty for the signals that name none.
    private static func account(of signal: ProcessSignal) -> String {
        switch signal {
        case .storeCommitted(let account), .commandsSubmitted(let account), .yieldRequested(let account), .ownershipReleased(let account),
            .sealingAccessRequested(let account):
            account.rawValue
        case .accountsChanged, .agentStatusChanged, .activationRequested, .logExportRequested:
            ""
        }
    }

    /// The signal of a code and account text.
    private static func signal(code: String, account text: String) -> ProcessSignal? {
        let account = try? AccountKey(text)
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
        default: return nil
        }
    }
}
