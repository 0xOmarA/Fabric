internal import FabricCore
internal import FabricMCPRelay
internal import Foundation
internal import os
internal import Synchronization

/// `fabric-mcp`, the bundled stdio helper (agent access 3.2): it reads no environment, parses no JSON and pumps lines
/// between its stdio and the agent's Mach service `<bundle id>.mcp`. Its one optional argument, `--claude-channel`,
/// only sets the mode it reports; any other argument prints the usage line and exits 64. It exits within 100 ms of
/// stdin's end, `SIGINT` or `SIGTERM`, and when its parent exits.
@main
enum BridgeMain {
    /// Runs the pump until it ends or the bridge is asked to stop.
    static func main() async {
        let terminal = StandardStreams()
        let arguments = Array(CommandLine.arguments.dropFirst())
        let mode: RelayMode
        switch arguments {
        case []: mode = .standard
        case ["--claude-channel"]: mode = .claudeChannel
        default:
            terminal.writeNotice(.usage)
            exit(RelayExit.usage.status)
        }
        let parent = getppid()
        guard parent > 1 else {
            exit(RelayExit.finished.status)
        }
        Log.agentAccess.info("bridge started")
        let service = BuildIdentity.bundleIdentifier + ".mcp"
        let upstream = XPCRelayUpstream(service: service, requirement: Self.requirement(on: BuildIdentity.bundleIdentifier))
        let pump = RelayPump(
            upstream: upstream, terminal: terminal, files: PosixRelayFiles(), clock: SystemRelayClock(), limits: .standard,
            mode: mode, parent: parent, relay: RelayIdentity.random())
        let stops = StopSignals(parent: parent)
        let status = await withTaskGroup(of: Int32.self) { group in
            group.addTask { await pump.run().status }
            group.addTask {
                await stops.first()
                return RelayExit.finished.status
            }
            let status = await group.next() ?? RelayExit.finished.status
            group.cancelAll()
            return status
        }
        Log.agentAccess.info("bridge stopped")
        exit(status)
    }

    /// The bridge's requirement on the agent: Fabric's identifier under Apple's anchor, signed by the bridge's own
    /// team when the bridge has one (agent access 3.2; AA-P2 records what the system accepts).
    static func requirement(on bundleIdentifier: String) -> String {
        guard let team = OwnSignature.team() else {
            return "identifier \"\(bundleIdentifier)\""
        }
        return "identifier \"\(bundleIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}

/// `SIGINT`, `SIGTERM` and the parent's exit, as one stream; the sources' handlers only yield (BB 6.4).
final class StopSignals: Sendable {
    /// The stops.
    private let stops: AsyncStream<Void>
    /// Producer of `stops`.
    private let stopper: AsyncStream<Void>.Continuation
    /// The sources, kept alive with this object and made inside its lock.
    private let sources = Mutex<[any DispatchSourceProtocol]>([])

    /// Watches the signals and `parent`.
    init(parent: Int32) {
        (stops, stopper) = AsyncStream.makeStream(of: Void.self)
        let stopper = stopper
        sources.withLock { sources in
            let queue = DispatchQueue(label: "fabric-mcp.stops")
            for number in [SIGINT, SIGTERM] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
                source.setEventHandler { stopper.yield() }
                source.resume()
                sources.append(source)
            }
            let watch = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: queue)
            watch.setEventHandler { stopper.yield() }
            watch.resume()
            sources.append(watch)
        }
    }

    /// Returns at the first stop.
    func first() async {
        for await _ in stops {
            return
        }
    }
}
