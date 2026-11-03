/// Random file names: 16 random bytes in lower-case hexadecimal, so a name reveals nothing about the content (attack
/// R2-NOTIFICATIONS-17). Staged ciphertext, the temporary plaintext area and the media cache's downloads all name their
/// files with it, so it sits beside the staging writer in FabricAPI (CR-W12-60).
package enum RandomName {
    /// A fresh name.
    package static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }.map(digits).joined()
    }

    /// The two lower-case hexadecimal digits of `byte`.
    private static func digits(_ byte: UInt8) -> String {
        let digits = Array("0123456789abcdef")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }
}
