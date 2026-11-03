/// The monogram hue of a Matrix ID (DESIGN.md C28, D35, Appendix C.1 item 3): the top three bits of the 64-bit FNV-1a
/// hash of the ID's UTF-8 bytes, as received.
///
/// People use their user ID and rooms and spaces their room ID, never a display name, so a rename never recolours
/// anyone and a person has one hue on every Mac, account and appearance. Swift's seeded `Hasher` changes from one
/// process to the next and is never used. The top bits, not the hash modulo 8, so IDs whose last letters differ by 8
/// do not share a hue.
nonisolated package enum MonogramHue {
    /// How many hues the palette has.
    package static let count = 8

    /// The hue index, 0 to 7, of `id`.
    package static func index(for id: String) -> Int {
        Int(truncatingIfNeeded: fnv1a(id) >> 61)
    }

    /// The 64-bit FNV-1a hash of `text`'s UTF-8 bytes.
    package static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}
