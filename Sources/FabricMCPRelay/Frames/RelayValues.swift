package import Foundation

/// The number the bridge gives one inbound line (agent access 3.2): increasing from 1 for the life of a bridge, kept
/// across reconnects, so the agent's acknowledgements, retained lines and drop answers name the line they belong to.
package struct LineSequence: Sendable, Hashable, Comparable, Codable {
    /// The number; the first line of a bridge is 1.
    package let value: UInt64

    /// A sequence number.
    package init(_ value: UInt64) {
        self.value = value
    }

    /// Order of arrival on stdin.
    package static func < (lhs: LineSequence, rhs: LineSequence) -> Bool {
        lhs.value < rhs.value
    }

    /// The number of the line after this one.
    package var next: LineSequence {
        LineSequence(value &+ 1)
    }
}

/// The 16 random bytes a bridge draws once at start and keeps across reconnects (agent access 3.2, 6.3): with a
/// line's sequence number it names a command that carries no `client_request_id`, so a replayed line joins what the
/// dead agent may already have started.
package struct RelayIdentity: Sendable, Hashable, Codable {
    /// Exactly 16 bytes.
    package let bytes: Data

    /// Wraps 16 bytes; any other count is refused, so no shorter identity can collide more easily.
    package init(bytes: Data) throws(RelayValueFault) {
        guard bytes.count == 16 else {
            throw .identityLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// A fresh identity from the system's random generator.
    package static func random() -> RelayIdentity {
        var generator = SystemRandomNumberGenerator()
        let bytes = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        return RelayIdentity(checked: bytes)
    }

    /// Wraps bytes whose count is already 16.
    private init(checked bytes: Data) {
        self.bytes = bytes
    }

    /// Decodes and re-checks the length, so a frame with a short identity never decodes.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let bytes = try container.decode(Data.self)
        guard bytes.count == 16 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "relay identity length")
        }
        self.bytes = bytes
    }

    /// Encodes the bytes alone.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bytes)
    }
}

/// An opaque note the agent attaches to a retained line (agent access 3.3: for a listen request, the number of URIs it
/// acknowledged). The bridge keeps it and sends it back with the replay; it never reads it.
package struct RelayNote: Sendable, Hashable, Codable {
    /// The agent's bytes, at most 64.
    package let bytes: Data

    /// A note; the agent keeps notes small, and the bridge refuses one over 64 bytes rather than hold it.
    package init(bytes: Data) throws(RelayValueFault) {
        guard bytes.count <= 64 else {
            throw .noteLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// Decodes and re-checks the bound.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let bytes = try container.decode(Data.self)
        guard bytes.count <= 64 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "relay note length")
        }
        self.bytes = bytes
    }

    /// Encodes the bytes alone.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bytes)
    }
}

/// Which entry the user configured (agent access 3.9, 8.7): only `--claude-channel` changes it, and the agent decides
/// what a channel connection may do.
package enum RelayMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// The plain stdio server (`fabric-mcp` with no argument).
    case standard
    /// The Claude Code channel entry (`fabric-mcp --claude-channel`), a legacy-only connection (agent access 3.6).
    case claudeChannel
}

/// The first frame of every session (agent access 3.2). It has exactly these fields: no test identity is a field of
/// any type the shipped relay compiles (3.10).
package struct BridgeHello: Sendable, Hashable, Codable {
    /// The frame protocol version; 1.
    package let version: Int
    /// The configured entry.
    package let mode: RelayMode
    /// The bridge's `getppid()`, used by the agent only as a cross-check of the kernel's answer (3.5).
    package let parent: Int32
    /// The bridge's identity across reconnects.
    package let relay: RelayIdentity
    /// Whether this session follows a dropped one (replays follow).
    package let resumed: Bool

    /// The frame protocol version this build speaks.
    package static let currentVersion = 1

    /// A hello of the current version.
    package init(mode: RelayMode, parent: Int32, relay: RelayIdentity, resumed: Bool) {
        version = Self.currentVersion
        self.mode = mode
        self.parent = parent
        self.relay = relay
        self.resumed = resumed
    }
}

/// One file transfer of a `FileInput` (agent access 7.7); at most one runs per bridge at a time.
package struct TransferID: Sendable, Hashable, Codable {
    /// The agent's number for the transfer.
    package let value: UInt64

    /// A transfer number.
    package init(_ value: UInt64) {
        self.value = value
    }
}

/// What the bridge found at a path, read from the descriptor it opened with `O_NOFOLLOW` (agent access 3.2 step 6).
package struct FileStat: Sendable, Hashable, Codable {
    /// The path with its folders' symbolic links resolved, accepted only when it names the open descriptor's device and
    /// inode (CR-W12-66), so the agent judges the location the bytes really come from.
    package let resolvedPath: String
    /// The file system's device number.
    package let device: Int64
    /// The inode.
    package let inode: UInt64
    /// The size in bytes.
    package let size: Int64
    /// The modification time in whole seconds since 1970.
    package let modifiedSeconds: Int64
    /// The nanoseconds within that second.
    package let modifiedNanoseconds: Int64

    /// A stat answer.
    package init(
        resolvedPath: String, device: Int64, inode: UInt64, size: Int64, modifiedSeconds: Int64,
        modifiedNanoseconds: Int64
    ) {
        self.resolvedPath = resolvedPath
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }
}

/// Why the bridge would not stat or read a file (agent access 3.2 step 6): a closed set, so no path or system error
/// text crosses back.
package enum FileRefusal: String, Sendable, Hashable, Codable, CaseIterable {
    /// Nothing exists at the path.
    case notFound
    /// The client's own rights do not allow opening it (sandbox, TCC, permissions).
    case notPermitted
    /// Not a regular file: a directory, a device, or a symbolic link as the last component.
    case notRegular
    /// Larger than the bound the agent named.
    case tooLarge
    /// Device, inode, size or modification time differ from what the user allowed.
    case changed
}

/// Values a relay type refuses to wrap.
package enum RelayValueFault: Error, Sendable, Equatable {
    /// A relay identity that is not 16 bytes.
    case identityLength(Int)
    /// A note over 64 bytes.
    case noteLength(Int)
}
