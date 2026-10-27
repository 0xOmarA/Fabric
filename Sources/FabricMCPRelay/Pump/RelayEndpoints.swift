package import Foundation

/// The relay's bounds (agent access 3.2, 3.3, 12.2). One value, so the bridge, the test host's relay and the tests read
/// the same numbers; `standard` is what ships.
package struct RelayLimits: Sendable, Hashable {
    /// Largest chunk of a line in one frame.
    package let chunkBytes: Int
    /// Largest inbound line (client to Fabric); a longer one is abandoned.
    package let inboundLineBytes: Int
    /// Most lines retained for replay.
    package let retainedLines: Int
    /// Most bytes of retained lines.
    package let retainedBytes: Int
    /// Most bytes of forwarded lines kept until their acknowledgement.
    package let unacknowledgedBytes: Int
    /// Most lines held or kept unacknowledged while no session exists.
    package let heldLines: Int
    /// How long the bridge looks for a new agent before it gives up.
    package let reconnectWindow: Duration
    /// The pause between two lookups while reconnecting.
    package let reconnectPause: Duration

    /// The shipped bounds: 256 KiB chunks, 5 MiB lines, 40 lines and 256 KiB retained, 256 KiB unacknowledged, 64 held
    /// lines, 30 seconds to reconnect with a lookup every 250 ms.
    package static let standard = RelayLimits(
        chunkBytes: 256 * 1024, inboundLineBytes: 5 * 1024 * 1024, retainedLines: 40, retainedBytes: 256 * 1024,
        unacknowledgedBytes: 256 * 1024, heldLines: 64, reconnectWindow: .seconds(30), reconnectPause: .milliseconds(250))

    /// Bounds for a test that needs small edges.
    package init(
        chunkBytes: Int, inboundLineBytes: Int, retainedLines: Int, retainedBytes: Int, unacknowledgedBytes: Int,
        heldLines: Int, reconnectWindow: Duration, reconnectPause: Duration
    ) {
        self.chunkBytes = chunkBytes
        self.inboundLineBytes = inboundLineBytes
        self.retainedLines = retainedLines
        self.retainedBytes = retainedBytes
        self.unacknowledgedBytes = unacknowledgedBytes
        self.heldLines = heldLines
        self.reconnectWindow = reconnectWindow
        self.reconnectPause = reconnectPause
    }
}

/// Where the pump's sessions come from: the Mach service in the bridge, a loopback port in the test host (3.10).
package protocol RelayUpstream: Sendable {
    /// Opens one session, or says why none can be opened now.
    func connect() async throws(RelayConnectFailure) -> any RelaySession
}

/// Why no session could be opened.
package enum RelayConnectFailure: Error, Sendable, Hashable {
    /// Nothing answers the name (agent access off, Fabric not installed, the agent restarting).
    case unavailable
    /// Something answered but failed the bridge's requirement on Fabric.
    case unverified
}

/// One session with the agent. `send` never suspends, so the pump's ordering holds without reentrancy: a frame sent
/// on a dropped session is discarded, and the drop shows as the end of `frames`.
package protocol RelaySession: Sendable {
    /// The agent's frames in order; finishes when the session drops.
    var frames: AsyncStream<AgentFrame> { get }
    /// Queues one frame.
    func send(_ frame: BridgeFrame)
    /// Returns once every frame queued so far has left this process, or the session dropped. The pump waits for it
    /// after each stdin read and each file chunk, so a slow agent holds the bridge back instead of growing its queue
    /// (3.2: one inbound chunk and one file chunk at a time; AA-B9).
    func drained() async
    /// Ends the session.
    func close()
}

/// The client's side of the pipes. Writes never suspend: stdout and stderr are the client's pipes, and nothing else
/// may happen between two parts of one line.
package protocol RelayTerminal: Sendable {
    /// The next bytes from stdin, at most `maximum`; `nil` at end of input or when the task is cancelled.
    func read(maximum: Int) async -> Data?
    /// Writes bytes to stdout.
    func writeOutput(_ bytes: Data)
    /// Writes one fixed line to stderr; no other text can reach it.
    func writeNotice(_ notice: BridgeNotice)
}

/// The pump's clock: the reconnect window, the pause between lookups and the end of the window a lookup is raced
/// against.
package protocol RelayClock: Sendable {
    /// Time since an arbitrary origin, monotonic.
    func now() -> Duration
    /// Suspends for `duration`; throws when the task is cancelled.
    func sleep(for duration: Duration) async throws(CancellationError)
    /// Suspends until `now()` reaches `deadline` (at once when it has); throws when the task is cancelled.
    func sleep(until deadline: Duration) async throws(CancellationError)
}

/// The system's continuous clock.
package struct SystemRelayClock: RelayClock {
    /// The origin `now()` counts from.
    private let origin = ContinuousClock.now

    /// A clock starting now.
    package init() {}

    /// Time since this clock was made.
    package func now() -> Duration {
        ContinuousClock.now - origin
    }

    /// Sleeps on the continuous clock.
    package func sleep(for duration: Duration) async throws(CancellationError) {
        do {
            try await Task.sleep(for: duration)
        } catch {
            throw CancellationError()
        }
    }

    /// Sleeps on the continuous clock until `deadline`.
    package func sleep(until deadline: Duration) async throws(CancellationError) {
        do {
            try await Task.sleep(until: origin + deadline, clock: .continuous)
        } catch {
            throw CancellationError()
        }
    }
}
