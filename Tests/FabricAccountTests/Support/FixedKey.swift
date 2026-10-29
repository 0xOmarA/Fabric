import FabricCore
import FabricStore

/// A sealing key that is always available and always the same 32 bytes: fixtures that seal rows but do not test custody
/// (the refresher's, the device bootstrap's) write through it, so no Keychain call and no custody check stands between
/// them and the store. A custody fixture's setup writes through one holding its item's key, so the rows it seals read
/// back under the key the custody check publishes later.
struct FixedKey: SealingKeyProvider {
    /// The key's bytes.
    let bytes: [UInt8]

    /// A key of `bytes`; by default 32 bytes of 9.
    init(bytes: [UInt8] = Array(repeating: 9, count: 32)) {
        self.bytes = bytes
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        guard let key = try? SealingKey(SecretBytes(bytes)) else {
            return .unavailable(.interactionRequired)
        }
        return .available(key)
    }
}
