/// The colour index of a Matrix ID (DESIGN.md C28, D35, Appendix C.1 item 3), from the 64-bit FNV-1a hash of the ID's
/// UTF-8 bytes, as received: a room's or space's monogram hue (one of eight, the top three bits of the hash after
/// MurmurHash3's 64-bit finaliser) and a person's default avatar pair (one of Slack's 26, the hash scaled to 26).
///
/// People use their user ID and rooms and spaces their room ID, never a display name, so a rename never recolours
/// anyone and a person has one colour on every Mac, account, launch and appearance. Swift's seeded `Hasher` changes
/// from one process to the next and is never used. The index comes from the hash's top bits, not the hash modulo the
/// count, so IDs whose last letters differ by the count do not share a colour. FNV-1a alone carries a change in the last
/// bytes into the low bits only, so IDs that differ only in their last characters (a server's sequential room IDs with
/// no server name, `!r1`, `!r2`, …) all took hue 0; the finaliser carries every bit into the top three, so each room
/// and space of such a server gets its own hue.
nonisolated package enum MonogramHue {
    /// How many hues the palette has.
    package static let count = 8

    /// The hue index, 0 to 7, of `id`.
    package static func index(for id: String) -> Int {
        Int(truncatingIfNeeded: finalised(fnv1a(id)) >> 61)
    }

    /// The index, 0 to `count` - 1, of `id` among `count` colours: the hash times `count`, keeping the high word, so
    /// the hash's top bits choose (for 8 this is the unfinalised hash's top three bits; people's default avatar pairs
    /// keep the plain hash, since user IDs always end in their server name and spread without the finaliser).
    package static func index(for id: String, among count: Int) -> Int {
        Int(truncatingIfNeeded: fnv1a(id).multipliedFullWidth(by: UInt64(max(1, count))).high)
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

    /// MurmurHash3's `fmix64`: every input bit reaches every output bit.
    package static func finalised(_ value: UInt64) -> UInt64 {
        var mixed = value
        mixed ^= mixed >> 33
        mixed = mixed &* 0xff51_afd7_ed55_8ccd
        mixed ^= mixed >> 33
        mixed = mixed &* 0xc4ce_b9fe_1a85_ec53
        mixed ^= mixed >> 33
        return mixed
    }
}
