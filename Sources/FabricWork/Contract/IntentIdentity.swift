package import FabricCore
package import FabricJSON
package import FabricStore

/// Stable identifier of an intent kind, persisted in `intent.kind` (backbone 4.3).
///
/// The raw value is `<owner>.<name>`, such as `sync.sendRoomEvent`; the registry refuses two kinds with one
/// identifier, and an intent row whose identifier this build has not registered is never run or written
/// (attack R3-INTEGRITY-10).
package struct IntentKindID: Sendable, Hashable, PublicLogValue {
    /// Raw value, `<owner>.<name>`.
    package let rawValue: String

    /// An identifier from its raw value.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The raw value; kind identifiers are Fabric constants and log `.public`.
    package var description: String { rawValue }
}

/// Persisted state carried between steps; encoded with FabricJSON and sealed (backbone 4.3).
///
/// A kind writes its payload at the current version of its `payloadVersions`, or at the lower version the payload
/// itself names (`writtenPayloadVersion`), and keeps a decoder for every older version it can still meet, so a row
/// written by an older build of the other role still runs.
package protocol IntentPayload: WrittenVersionPayload, Sendable, Equatable, JSONCodable {}

/// A payload of a command or an intent that may name the version it is written at (backbone 4.2).
package protocol WrittenVersionPayload {
    /// The lowest version that expresses this payload, which the row or command is written at: an older build that
    /// reads that version keeps running it, and only a payload a reader cannot decode is written at a version that
    /// reader does not know (and holds as foreign). Nil writes the kind's current version.
    var writtenPayloadVersion: Int64? { get }
}

extension WrittenVersionPayload {
    /// The kind's current version.
    package var writtenPayloadVersion: Int64? { nil }
}

/// One step of a kind, persisted by raw value in `intent.step` (backbone 4.3).
///
/// A raw value this build does not know (written by a newer build) makes the row foreign: it is neither run
/// nor written here.
package protocol IntentStep: Sendable, Hashable, RawRepresentable where RawValue == String {}

/// The kind-scoped natural key of an intent (`intent.idempotency_key`, backbone 4.5).
///
/// The bytes are the kind identifier, a zero byte and the natural key, so two kinds can share a natural key
/// without colliding in the store-wide `intent_live_key` index. `INSERT ... ON CONFLICT DO NOTHING` against
/// that index never queues the same live work twice, while a failed or cancelled row never blocks a successor
/// with the same key (attack R3-INTEGRITY-06).
///
/// ```swift
/// let key = IdempotencyKey(kind: SendKind.id, naturalText: "room:!r:example.org|fabXYZ")
/// ```
package struct IdempotencyKey: Sendable, Hashable {
    /// The stored bytes.
    package let bytes: [UInt8]

    /// The key of `natural` within `kind`.
    package init(kind: IntentKindID, natural: [UInt8]) {
        bytes = Array(kind.rawValue.utf8) + [0] + natural
    }

    /// The key of a natural key spelled as text within `kind`.
    package init(kind: IntentKindID, naturalText: String) {
        self.init(kind: kind, natural: Array(naturalText.utf8))
    }

    /// The key of a command-born intent with no natural key of its own: the command's identity.
    package init(kind: IntentKindID, command: CommandID) {
        self.init(kind: kind, natural: command.bytes)
    }

    /// Wraps bytes read from storage.
    init(stored bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// The payload versions a kind or command payload declares (backbone 4.2, attack R3-INTEGRITY-10).
///
/// Plain numbers, so a kind can declare them in a `static let`; the registry validates them into a
/// `PayloadVersionRange` and refuses the registration when they are not positive or out of order.
///
/// ```swift
/// static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)
/// ```
package struct DeclaredPayloadVersions: Sendable, Hashable {
    /// The oldest version whose decoder this build still carries.
    package let oldestReadable: Int64
    /// The version this build writes.
    package let current: Int64

    /// Versions from their numbers.
    package init(oldestReadable: Int64, current: Int64) {
        self.oldestReadable = oldestReadable
        self.current = current
    }

    /// A payload that has only ever had one version.
    package static let firstOnly = DeclaredPayloadVersions(oldestReadable: 1, current: 1)
}

/// Validated payload versions: every version from `oldestReadable` to `current` decodes in this build.
package struct PayloadVersionRange: Sendable, Hashable {
    /// The version a payload asking for `requested` is written at: that version when this range reads it, else
    /// `current`.
    package func written(_ requested: Int64?) -> PayloadVersion {
        guard let requested, let version = try? PayloadVersion(requested), reads(version) else {
            return current
        }
        return version
    }

    /// The oldest readable version.
    package let oldestReadable: PayloadVersion
    /// The version this build writes.
    package let current: PayloadVersion

    /// Validates declared versions.
    package init(_ declared: DeclaredPayloadVersions) throws(PayloadVersionRangeError) {
        let oldest: PayloadVersion
        let current: PayloadVersion
        do {
            oldest = try PayloadVersion(declared.oldestReadable)
            current = try PayloadVersion(declared.current)
        } catch {
            throw .notPositive(declared)
        }
        guard oldest <= current else {
            throw .oldestAfterCurrent(declared)
        }
        oldestReadable = oldest
        self.current = current
    }

    /// Whether this build can decode a payload written at `version`.
    package func reads(_ version: PayloadVersion) -> Bool {
        oldestReadable <= version && version <= current
    }
}

/// Why declared payload versions were refused.
package enum PayloadVersionRangeError: Error, Sendable, Equatable {
    /// A version below 1.
    case notPositive(DeclaredPayloadVersions)
    /// The oldest readable version is newer than the current one.
    case oldestAfterCurrent(DeclaredPayloadVersions)
}
