import FabricCore
import FabricStore

/// A sealing key that is always available and always the same 32 bytes: fixtures that seal rows but do not test custody
/// (the refresher's, the device bootstrap's) write through it, so no Keychain call and no custody check stands between
/// them and the store.
struct FixedKey: SealingKeyProvider {
    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        guard let key = try? SealingKey(SecretBytes(Array(repeating: 9, count: 32))) else {
            return .unavailable(.interactionRequired)
        }
        return .available(key)
    }
}
