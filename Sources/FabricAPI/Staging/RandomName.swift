internal import FabricCore

/// Random file names: 16 random bytes in lower-case hexadecimal, so a name reveals nothing about the content (attack
/// R2-NOTIFICATIONS-17). Staged ciphertext, the temporary plaintext area and the media cache's downloads all name their
/// files with it, so it sits beside the staging writer in FabricAPI (CR-W12-60).
package enum RandomName {
    /// A fresh name.
    package static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return Hexadecimal.encode((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
