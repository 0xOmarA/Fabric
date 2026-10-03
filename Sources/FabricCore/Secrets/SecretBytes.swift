internal import Synchronization

/// Any key material: store and sealing keys, Olm and Megolm keys, cross-signing, backup and SSSS keys
/// (backbone 7.3, EI E10).
///
/// Unloggable by construction: no printable, debug-printable, streamable or `Encodable` conformance, and
/// a mirror with no children, so a logger refuses it at compile time and every indirect path prints only
/// the type name (F14). The bytes are reachable only through `withSecretBytes`, callable from files on
/// `scripts/reveal-allowlist.txt` (lint L5). The storage is zeroed when the last copy goes away (best
/// effort, defence in depth, EI R10). Not `Equatable`: comparing secrets is FabricCrypto's constant-time
/// job.
package struct SecretBytes: Sendable, CustomReflectable {
    /// The shared, zeroing storage.
    private let storage: SecretStorage

    /// Takes ownership of key material.
    package init(_ bytes: [UInt8]) {
        storage = SecretStorage(bytes)
    }

    /// The number of bytes (not secret).
    package var count: Int { storage.count }

    /// Runs `body` with the bytes; the only accessor (reveal allowlist, lint L5).
    package func withSecretBytes<Result, Failure: Error>(
        _ body: ([UInt8]) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try storage.read(body)
    }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The storage of a `SecretBytes`, zeroed on deinit.
private final class SecretStorage: Sendable {
    /// The bytes behind a lock, so the zeroing in `deinit` and reads never race.
    private let bytes: Mutex<[UInt8]>
    /// The byte count, fixed at creation.
    let count: Int

    /// Holds `bytes`.
    init(_ bytes: [UInt8]) {
        count = bytes.count
        self.bytes = Mutex(bytes)
    }

    /// Runs `body` with the bytes.
    func read<Result, Failure: Error>(_ body: ([UInt8]) throws(Failure) -> Result) throws(Failure) -> Result {
        let snapshot = bytes.withLock { $0 }
        return try body(snapshot)
    }

    /// Overwrites the bytes in place before the memory is released.
    deinit {
        bytes.withLock { buffer in
            buffer.replaceSubrange(buffer.indices, with: repeatElement(0, count: buffer.count))
        }
    }
}
