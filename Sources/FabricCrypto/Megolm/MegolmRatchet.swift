package import FabricCore

/// The index of a Megolm message: the ratchet counter i, a 32-bit value (`megolm.md`).
package struct MessageIndex: Sendable, Hashable, Comparable {
    /// The counter value.
    package let value: UInt32

    /// The index with this counter value.
    package init(_ value: UInt32) {
        self.value = value
    }

    /// Orders by counter value.
    package static func < (lhs: MessageIndex, rhs: MessageIndex) -> Bool { lhs.value < rhs.value }
}

/// The four-part Megolm ratchet R(i) at index i (`megolm.md`, "The Megolm ratchet algorithm").
///
/// Advancing re-seeds the lower parts from a higher part every 2^8, 2^16 and 2^24 steps, so any distance
/// costs at most 1,020 HMACs (V4: a 20,000-index jump is about 0.1 ms). The counter wraps at 2^32 as
/// libolm's does; an outbound session is rotated long before that (EI 1.19).
package struct MegolmRatchet: Sendable, CustomReflectable {
    /// R(i,0) ‖ R(i,1) ‖ R(i,2) ‖ R(i,3), 128 bytes.
    package let parts: SecretBytes
    /// The index i.
    package let index: MessageIndex

    /// The size of the ratchet value in bytes.
    package static let length = 128
    /// The size of one part in bytes.
    private static let partLength = 32

    /// A ratchet from its value and index; the value must be 128 bytes.
    package init(parts: SecretBytes, index: MessageIndex) throws(MegolmError) {
        guard parts.count == Self.length else {
            throw .malformedSessionKey
        }
        self.parts = parts
        self.index = index
    }

    /// A new ratchet of 1,024 random bits at index 0.
    static func random(using generator: inout some RandomNumberGenerator) -> MegolmRatchet {
        MegolmRatchet(checked: RandomBytes.secret(count: length, using: &generator), index: MessageIndex(0))
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// The ratchet one step later (libolm `megolm_advance`): the counter increments and the parts from the
    /// highest one that rolled over downwards are re-derived from it.
    package func advanced() -> MegolmRatchet {
        let counter = index.value &+ 1
        let level = [UInt32(0x00FF_FFFF), 0x0000_FFFF, 0x0000_00FF].firstIndex { counter & $0 == 0 } ?? 3
        let rehashed = parts.withSecretBytes { bytes in
            Self.rehash(Self.split(bytes), from: level)
        }
        return MegolmRatchet(checked: SecretBytes(rehashed.flatMap { $0 }), index: MessageIndex(counter))
    }

    /// The ratchet at `target` (libolm `megolm_advance_to`); a target below the current index wraps around
    /// 2^32 as libolm's counter does, so callers advance only forwards from a known earlier ratchet.
    package func advanced(to target: MessageIndex) -> MegolmRatchet {
        let result = parts.withSecretBytes { bytes in
            (0..<4).reduce(into: RatchetWalk(parts: Self.split(bytes), counter: index.value)) { walk, level in
                let shift = UInt32((3 - level) * 8)
                let distance = ((target.value >> shift) &- (walk.counter >> shift)) & 0xFF
                let steps = distance == 0 ? (target.value < walk.counter ? 0x100 : 0) : distance
                guard steps > 0 else {
                    return
                }
                for _ in 1..<steps {
                    walk.parts[level] = Self.hash(walk.parts[level], part: level)
                }
                walk.parts = Self.rehash(walk.parts, from: level)
                walk.counter = target.value & (UInt32.max << shift)
            }
        }
        return MegolmRatchet(checked: SecretBytes(result.parts.flatMap { $0 }), index: target)
    }

    /// The AES key, HMAC key and IV for the message at this index (`MEGOLM_KEYS`).
    func cipherKeys() throws(MegolmError) -> CipherKeys {
        do {
            return try CipherKeys(parts, info: "MEGOLM_KEYS")
        } catch {
            throw .cipher(error)
        }
    }

    /// Whether this ratchet equals `other`, compared in constant time.
    func equals(_ other: MegolmRatchet) -> ByteEquality {
        guard index == other.index else {
            return .different
        }
        return other.parts.withSecretBytes { ConstantTime.equal(parts, $0) }
    }

    /// A ratchet whose value is known to be 128 bytes.
    private init(checked parts: SecretBytes, index: MessageIndex) {
        self.parts = parts
        self.index = index
    }

    /// The four 32-byte parts of a ratchet value.
    private static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        (0..<4).map { Array(bytes.dropFirst($0 * partLength).prefix(partLength)) }
    }

    /// Re-derives parts `level` to 3 from part `level`, highest first so every one uses the old value:
    /// R(j) = H_j(R(level)) with H_j(A) = HMAC(A, j).
    private static func rehash(_ parts: [[UInt8]], from level: Int) -> [[UInt8]] {
        let seed = parts[level]
        return parts.enumerated().map { $0.offset >= level ? hash(seed, part: $0.offset) : $0.element }
    }

    /// H_part(value) = HMAC-SHA-256 keyed with `value` over the single byte `part`.
    private static func hash(_ value: [UInt8], part: Int) -> [UInt8] {
        HMACSHA256.tag(rawKey: value, message: [UInt8(truncatingIfNeeded: part)])
    }
}

/// The parts and counter of an `advanced(to:)` walk.
private struct RatchetWalk {
    /// The four parts reached so far.
    var parts: [[UInt8]]
    /// The counter those parts belong to.
    var counter: UInt32
}
