internal import FabricMCP
internal import FabricRuntime
internal import FabricStore

/// The parts of a host that differ between a `FabricHost` process and a member of an in-process rig of hosts
/// (docs/TESTING.md 2 "Processes"; PN 4.4), chosen once where the host is composed. Everything else, the runtime, the
/// stores, the control lines and the clocks, is the same code in both.
///
/// | Part | `FabricHost` process (`process(_:output:)`) | Rig member |
/// |---|---|---|
/// | `process` | `ProcessIdentity.current` | a stand-in pid and a drawn instance per member |
/// | `signals` | `HostSignals`: `DistributedNotificationCenter` or the relay of `--signals` | the rig's signal bus |
/// | `probe` | `HostHolderProbe` (app, the process table) or `NoHolderProbe` (agent) | the rig's probe, which maps a pid to a member |
/// | `lifeline` | `standardStreams`: standard input and `SIGTERM`, and the process exits when the host ends | `inProcess`: the rig hands lines and stops to the member, whose run returns |
/// | `accessListening` | `loopback`: `HostAccessListener` on `--access-port`, where the relay connects | `loopback`, or `supplied`: a listener the rig opens connections on in process |
///
/// ```swift
/// let platform = HostPlatform.process(options, output: output)
/// let member = try await HostMember.start(options, platform: platform, output: output)
/// ```
struct HostPlatform: Sendable {
    /// Who the host is in lock holder records, stores it creates, `status` and `ready`, and the signals it posts.
    let process: ProcessIdentity
    /// How the host's signals reach the other hosts of the root and theirs reach it.
    let signals: any HostSignalPort
    /// How the host confirms a lock holder before escalating a yield (backbone 3.3).
    let probe: any HolderProbe
    /// What carries the host's control lines and stop request, and how its end ends the run.
    let lifeline: HostLifeline
    /// Where an agent-access host's server takes its connections (`--agent-access on` or `fixtures`).
    let accessListening: HostAccessListening

    /// A platform from its parts: a rig's, its agent-access server on the loopback port unless `accessListening` says.
    init(
        process: ProcessIdentity, signals: any HostSignalPort, probe: any HolderProbe, lifeline: HostLifeline,
        accessListening: HostAccessListening = .loopback
    ) {
        self.process = process
        self.signals = signals
        self.probe = probe
        self.lifeline = lifeline
        self.accessListening = accessListening
    }

    /// The platform of a `FabricHost` process run with `options`, reporting relayed signals and probe answers to `output`.
    static func process(_ options: HostOptions, output: HostOutput) -> HostPlatform {
        let process = ProcessIdentity.current
        return HostPlatform(
            process: process,
            signals: HostSignals(root: options.paths, process: process, yieldRequests: options.yieldRequests, channel: options.signals.channel(output: output)),
            probe: options.role.holderProbe(output: output), lifeline: .standardStreams)
    }
}

/// A host's signals as its platform carries them (backbone 2.5): what the runtime posts and reads, and the delivery of a
/// signal another host posted that the harness relayed (the `signal` line).
protocol HostSignalPort: ProcessSignals {
    /// Delivers `signal`, which another host posted, to this host's subscribers when its channel takes relayed signals.
    func relayed(_ signal: ProcessSignal) -> RelayedSignal
}

/// What carries a host's control lines and its stop request, and what the end of the host ends (PN 4.4).
enum HostLifeline: Sendable, Equatable {
    /// A `FabricHost` process: control lines on standard input, whose end quits the host (a test process that dies takes
    /// its hosts with it); `SIGTERM` stops it; the process exits once the host ended, without draining the tasks a
    /// blocking read of standard input may hold.
    case standardStreams
    /// A member of an in-process rig: its composer hands it control lines (`HostMember.controller`) and stops
    /// (`HostMember.terminate()`), and `HostMember.run()` returns once the host ended and every task of it ended too.
    case inProcess
}

/// Where a host's agent-access server takes its connections (agent access 3.10, 17.3).
enum HostAccessListening: Sendable {
    /// Loopback TCP on the `--access-port` (`HostAccessListener`): a `FabricHost` process's, which the relay reaches.
    case loopback
    /// A listener the rig hands an in-process member and opens connections on itself; nothing is bound, so
    /// `accessListening` names no port.
    case supplied(any MCPListener)
}
