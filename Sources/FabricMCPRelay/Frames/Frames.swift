package import Foundation

/// What the bridge sends the agent (agent access 3.2, 3.3). Lines travel as opaque bytes in chunks of at most
/// 256 KiB; the bridge never parses them. `Codable`, because the Swift XPC API encodes `Codable` values.
package enum BridgeFrame: Sendable, Hashable, Codable {
    /// The first frame of every session.
    case hello(BridgeHello)
    /// Part of inbound line `seq`, at most 256 KiB.
    case lineChunk(seq: LineSequence, bytes: Data)
    /// The newline that ends inbound line `seq`.
    case lineEnd(seq: LineSequence)
    /// Inbound line `seq` passed the 5 MiB bound; the rest of it up to its newline was discarded (3.7).
    case lineAbandoned(seq: LineSequence)
    /// A retained line sent again on a resumed session, with the note the agent attached when it retained it.
    case replay(seq: LineSequence, bytes: Data, note: RelayNote?)
    /// What the bridge found at a path the agent asked it to stat (7.7).
    case fileStat(transfer: TransferID, stat: FileStat)
    /// Part of a file the agent asked it to read, at most 256 KiB.
    case fileChunk(transfer: TransferID, bytes: Data)
    /// The end of a file read, with the number of bytes sent.
    case fileEnd(transfer: TransferID, size: Int64)
    /// Why a stat or read was refused.
    case fileRefused(transfer: TransferID, reason: FileRefusal)
}

/// What the agent sends the bridge (agent access 3.2, 3.3).
package enum AgentFrame: Sendable, Hashable, Codable {
    /// A whole outbound line of at most 256 KiB, written to stdout followed by a newline. When it answers request
    /// `settles`, the drop answer of that request is discarded in the same step, so a drop can never leave the request
    /// answered twice or not at all.
    case line(bytes: Data, settles: LineSequence?)
    /// Part of a longer outbound line, written to stdout as it arrives.
    case lineChunk(bytes: Data)
    /// The end of a chunked outbound line: the bridge writes the newline and, as for `line`, settles the request it
    /// answers.
    case lineEnd(settles: LineSequence?)
    /// Inbound line `seq` was parsed and needs nothing kept: a notification, a response, or a line answered at once.
    case received(seq: LineSequence)
    /// Keep inbound line `seq` (its bytes sent back, since the bridge kept only chunks) to replay after a reconnect.
    case retain(seq: LineSequence, bytes: Data, note: RelayNote?)
    /// Stop keeping retained line `seq`.
    case release(seq: LineSequence)
    /// The answer to write for request `seq` if the session drops before it is settled.
    case onDrop(seq: LineSequence, bytes: Data)
    /// The answer to write for retained request `seq` if the bridge exits without a new session.
    case onGiveUp(seq: LineSequence, bytes: Data)
    /// Request `seq` needs no answer any more (the client cancelled it): discard its drop answer.
    case settled(seq: LineSequence)
    /// Stat `path` for a `FileInput` of an approved client's call (7.7).
    case statFile(transfer: TransferID, path: String)
    /// Read `path`, refusing unless it still matches `expected` and is no larger than `maxBytes` (7.7).
    case readFile(transfer: TransferID, path: String, expected: FileStat, maxBytes: Int64)
    /// The agent ends the session; the bridge writes the reason's fixed line and exits.
    case close(CloseReason)
}

/// Why the agent closed a session, each with one fixed stderr line (agent access 3.4, 3.7).
package enum CloseReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// Agent access is off.
    case accessOff
    /// A 2025-06-18 session received a line over the inbound bound, which that revision cannot answer (3.7).
    case lineTooLong
    /// The connection bounds of 12.2 are reached.
    case tooManyConnections
    /// The launching client could not be measured or failed the kernel cross-check (3.5).
    case unidentifiable
    /// The measured client exited.
    case clientExited
    /// The agent is stopping.
    case agentStopping
    /// The bridge spoke a frame protocol version the agent does not.
    case unsupportedVersion

    /// The fixed line the bridge writes for this reason.
    package var notice: BridgeNotice {
        switch self {
        case .accessOff: .unavailable
        case .lineTooLong: .lineTooLong
        case .tooManyConnections: .tooManyConnections
        case .unidentifiable: .unidentifiable
        case .clientExited: .clientExited
        case .agentStopping: .agentGone
        case .unsupportedVersion: .unsupportedVersion
        }
    }
}

/// Every line the bridge may write to stderr (agent access 3.2, 3.3). Clients persist a server's stderr, so nothing
/// else reaches it: the pump's output takes this type, never text.
package enum BridgeNotice: String, Sendable, Hashable, CaseIterable {
    /// The Mach service is missing or agent access is off.
    case unavailable = "fabric-mcp: Fabric's agent access is off or Fabric is not installed for this user."
    /// The agent failed the bridge's code requirement.
    case unverified = "fabric-mcp: could not verify Fabric."
    /// An argument other than `--claude-channel`.
    case usage = "fabric-mcp: usage: fabric-mcp [--claude-channel]"
    /// The session dropped while an outbound line was partly written (3.3 step 1).
    case replyCut = "fabric-mcp: Fabric's agent stopped while sending a reply; restart this server in your app."
    /// The session dropped while a line too large to keep was unacknowledged (3.3 step 3).
    case requestCut = "fabric-mcp: Fabric's agent stopped while reading a long message; restart this server in your app."
    /// No agent came back within 30 seconds (3.3).
    case agentGone = "fabric-mcp: Fabric's agent did not come back; restart this server in your app."
    /// A 2025-06-18 session was closed for an over-long line (3.7).
    case lineTooLong = "fabric-mcp: a message was longer than Fabric accepts; the session was closed."
    /// The agent's connection bounds are reached.
    case tooManyConnections = "fabric-mcp: Fabric has too many agent connections open; close one and restart this server."
    /// The client could not be measured.
    case unidentifiable = "fabric-mcp: Fabric could not identify the app that started this server."
    /// The measured client exited.
    case clientExited = "fabric-mcp: the app that started this server exited."
    /// The agent and the bridge speak different frame versions.
    case unsupportedVersion = "fabric-mcp: this server and Fabric's agent are different versions; restart this server."

    /// The line's bytes with its newline.
    package var bytes: Data {
        Data((rawValue + "\n").utf8)
    }
}

/// How the bridge ends (agent access 3.2): its process exit status.
package enum RelayExit: Sendable, Hashable {
    /// Stdin reached its end, or a signal or the parent's exit asked it to stop: status 0.
    case finished
    /// Fabric is unavailable, unverifiable, or the session ended in a way the bridge cannot recover from: 69.
    case unavailable
    /// The command line was wrong: 64.
    case usage

    /// The process exit status (`EX_UNAVAILABLE`, `EX_USAGE`).
    package var status: Int32 {
        switch self {
        case .finished: 0
        case .unavailable: 69
        case .usage: 64
        }
    }
}
