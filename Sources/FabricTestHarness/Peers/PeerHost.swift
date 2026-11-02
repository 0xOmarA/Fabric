internal import FabricJSON
package import Foundation
internal import Synchronization

/// One Python process that hosts many nio peers (`Tests/Peers/nio/peer_host.py`, ES 1.13.2).
///
/// A test process that starts one interpreter per nio peer pays for one Python start and one import of nio, aiohttp
/// and vodozemac per peer, and the integration and system runs start well over a hundred. The host is one process for
/// all of them: `NioPeer.start` opens a peer on the process-wide host (`shared()`), which is launched by the first
/// peer and runs until the test process exits (its standard input is the lifeline, as for every counterpart). Each
/// peer has its own nio client and its own store folder on the host, and the host loads each extension folder's
/// modules once, however many peers name it.
///
/// Every line to and from the host names its peer (`"peer"`): the host reads its output once and hands each line to
/// the inbox of the peer it names, so a peer's answers and events reach only that peer's `JSONLinePeer`, which works
/// as it does for a process of its own. When the host's output ends (it died), every peer's waits fail with the
/// host's exit and log tail.
///
/// A test that must end a peer's process (killing the counterpart under a command) launches a dedicated host with
/// `launch()` and stops or kills only that one; the shared host is never killed.
package final class PeerHost: Sendable {
    /// The host's Python process.
    package let process: ManagedProcess
    /// The inboxes of the open peers by name, and the next peer's number.
    private let routes: RouteTable

    /// A host on `process`, whose output it starts routing at once.
    private init(process: ManagedProcess) {
        self.process = process
        let routes = RouteTable()
        self.routes = routes
        process.output.watch(
            LineWatcher(
                onLine: { line in
                    routes.route(line)
                    return .keepWatching
                },
                onEnd: { routes.end() }))
    }

    /// The process-wide host, launched by its first caller (and again if it died).
    package static func shared() async throws(HarnessFailure) -> PeerHost {
        try await SharedPeerHost.instance.host()
    }

    /// How many times this process launched the shared host: one once it runs, however many peers it hosts.
    package static func sharedLaunches() async -> Int {
        await SharedPeerHost.instance.launches
    }

    /// Launches a host of its own, for a test that ends the host's process; stop it with `stop()`.
    package static func launch() async throws(HarnessFailure) -> PeerHost {
        PeerHost(process: try await PythonPeer.launchProcess(name: "nio-peer-host", script: "nio/peer_host.py"))
    }

    /// Whether the host's output is still open, so it can take new peers.
    package var isRunning: Bool {
        routes.isOpen
    }

    /// How many peers are open on the host.
    package var openPeers: Int {
        routes.count
    }

    /// Opens a peer on the host whose extension modules are those of the folders `extensions` (`ext_*.py`); `label`
    /// goes into the peer's name, which the host's log shows on every line of the peer.
    package func open(label: String, extensions: [URL]) async throws(HarnessFailure) -> HostedPeer {
        let inbox = PeerInbox()
        guard let name = routes.register(inbox, label: label) else {
            let exit = await process.exited()
            throw .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
        }
        let peer = JSONLinePeer(hostedOn: HostedChannel(host: self, name: name), inbox: inbox)
        let answer: JSONView
        do {
            answer = try await peer.send(
                "open_peer", ["extensions": .array(extensions.map { .string($0.path(percentEncoded: false)) })])
        } catch {
            unroute(name)
            inbox.end()
            throw error
        }
        do {
            return HostedPeer(peer: peer, placement: try Self.placement(name: name, answer: answer))
        } catch {
            await peer.stop()
            throw error
        }
    }

    /// Stops a host from `launch()`: closes its input, which closes every peer on it, and returns once it exited.
    package func stop() async {
        process.closeInput()
        _ = await process.exited()
    }

    /// Takes the peer `name` off the routes; lines for it are ignored from now on.
    func unroute(_ name: String) {
        routes.remove(name)
    }

    /// The placement of the peer `name` from its `open_peer` answer.
    private static func placement(name: String, answer: JSONView) throws(HarnessFailure) -> PeerPlacement {
        let fields: OpenAnswer
        do {
            fields = OpenAnswer(
                pid: try answer.decode(Int.self, at: "pid"),
                store: try answer.decode(String.self, at: "store"),
                loaded: try answer.decode([String].self, at: "loaded"),
                bytecodeCache: try answer.decode(String.self, at: "pycache_prefix"))
        } catch {
            throw .malformed(what: "open_peer result", reason: "\(error)")
        }
        guard let processIdentifier = Int32(exactly: fields.pid) else {
            throw .malformed(what: "open_peer result", reason: "pid \(fields.pid) is not a process identifier")
        }
        return PeerPlacement(
            name: name, processIdentifier: processIdentifier,
            store: URL(filePath: fields.store, directoryHint: .isDirectory),
            loadedExtensions: fields.loaded.map { URL(filePath: $0, directoryHint: .notDirectory) },
            bytecodeCache: URL(filePath: fields.bytecodeCache, directoryHint: .isDirectory))
    }

    /// The fields of an `open_peer` answer as the host wrote them.
    private struct OpenAnswer {
        /// The host's process identifier.
        let pid: Int
        /// The peer's store folder.
        let store: String
        /// The extension modules this open loaded.
        let loaded: [String]
        /// The bytecode cache folder.
        let bytecodeCache: String
    }
}

/// The routing table of a `PeerHost`: which inbox each peer name's lines go to, shared with the host's output watcher.
private final class RouteTable: Sendable {
    /// The guarded table.
    private let state = Mutex(Routes())

    /// Whether the host's output is still open.
    var isOpen: Bool {
        state.withLock { $0.output == .open }
    }

    /// How many peers are routed.
    var count: Int {
        state.withLock { $0.inboxes.count }
    }

    /// Adds `inbox` under a new name built from `label`; `nil` when the host's output already ended.
    func register(_ inbox: PeerInbox, label: String) -> String? {
        state.withLock { routes in
            guard routes.output == .open else {
                return nil
            }
            let name = "\(routes.nextNumber):\(label)"
            routes.nextNumber += 1
            routes.inboxes[name] = inbox
            return name
        }
    }

    /// Removes the peer `name`.
    func remove(_ name: String) {
        state.withLock { _ = $0.inboxes.removeValue(forKey: name) }
    }

    /// Hands `line` to the inbox of the peer it names; a line naming no open peer (a `bad_request` answer, a late
    /// line of a closed peer) is dropped.
    func route(_ line: String) {
        guard let document = try? JSONDocument.parse(Array(line.utf8)),
            let name = document.root[JSONKey("peer")].flatMap({ try? $0.string() }),
            let inbox = state.withLock({ $0.inboxes[name] })
        else {
            return
        }
        inbox.receive(document: document)
    }

    /// Marks the output ended and ends every routed inbox, so every peer's waits fail with the host's exit.
    func end() {
        let open = state.withLock { routes in
            routes.output = .ended
            defer { routes.inboxes = [:] }
            return Array(routes.inboxes.values)
        }
        for inbox in open {
            inbox.end()
        }
    }

    /// The table.
    private struct Routes: Sendable {
        /// The open peers' inboxes by name.
        var inboxes: [String: PeerInbox] = [:]
        /// The number the next peer's name starts with.
        var nextNumber = 1
        /// Whether the host's output is still open.
        var output = HostOutput.open
    }

    /// Whether the host's output is still open.
    private enum HostOutput: Sendable, Equatable {
        /// Lines may still arrive; peers may open.
        case open
        /// The host is gone.
        case ended
    }
}

/// A peer just opened on a `PeerHost`: its connection and where it runs.
package struct HostedPeer: Sendable {
    /// The JSON-line connection to the peer.
    package let peer: JSONLinePeer
    /// Where it runs.
    package let placement: PeerPlacement
}

/// Where a hosted peer runs, as its host reported when it opened the peer.
package struct PeerPlacement: Sendable, Equatable {
    /// The peer's name on its host.
    package let name: String
    /// The process identifier of the Python interpreter the peer runs in.
    package let processIdentifier: Int32
    /// The peer's own nio store folder, deleted when the peer closes.
    package let store: URL
    /// The extension modules this open loaded into the host; empty for every later peer naming the same folders.
    package let loadedExtensions: [URL]
    /// The interpreter's bytecode cache folder (`sys.pycache_prefix`).
    package let bytecodeCache: URL
}

/// The single flight that launches the process-wide `PeerHost`: callers that arrive while it starts wait for that one
/// launch, and a host that died is replaced by the next caller.
private actor SharedPeerHost {
    /// The process's shared-host launcher.
    static let instance = SharedPeerHost()

    /// The launch of the current host, running or finished.
    private var current: Task<Result<PeerHost, HarnessFailure>, Never>?
    /// How many hosts this launcher launched.
    private(set) var launches = 0

    /// The running shared host, launched now when there is none or the last one died.
    func host() async throws(HarnessFailure) -> PeerHost {
        let start: Task<Result<PeerHost, HarnessFailure>, Never>
        if let current {
            start = current
        } else {
            launches += 1
            start = Task { () async -> Result<PeerHost, HarnessFailure> in
                do throws(HarnessFailure) {
                    return .success(try await PeerHost.launch())
                } catch {
                    return .failure(error)
                }
            }
            current = start
        }
        switch await start.value {
        case .success(let host) where host.isRunning:
            return host
        case .success:
            forget(start)
            return try await host()
        case .failure(let failure):
            forget(start)
            throw failure
        }
    }

    /// Drops `start` when it is still the current launch, so the next caller launches anew.
    private func forget(_ start: Task<Result<PeerHost, HarnessFailure>, Never>) {
        if current == start {
            current = nil
        }
    }
}
