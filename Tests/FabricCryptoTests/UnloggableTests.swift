import FabricCore
import FabricCrypto
import FabricTestTime
import Foundation
import Testing

/// Secret-bearing FabricCrypto types print nothing of their contents (backbone 7.3, EI E10, C63, C65).
/// Weaker oracle: Swift's own printing paths are the counterpart; `scripts/check-unloggable.sh` covers the
/// compile-time half once the types are listed in its table.
struct UnloggableTests {
    /// Every indirect way a value can turn into text.
    private func renderings(_ value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped]
    }

    /// No rendering of an account, an Olm session, a Megolm session or key, or a private key contains the
    /// Base64 or hexadecimal form of any secret byte string it holds.
    @Test func secretTypesRenderOnlyTheirTypeNames() throws {
        // Arrange
        var generator = SplitMix64(seed: 99)
        let pair = try OlmPair.established(using: &generator)
        let outbound = try Megolm.newOutbound(using: &generator)
        let sessionKey = try Megolm.sessionKey(outbound)
        let secrets = [
            pair.aliceAccount.identityKey.secret.revealed, pair.aliceAccount.signingKey.seed.revealed,
            outbound.ratchet.parts.revealed, sessionKey.bytes.revealed,
        ]
        let values: [Any] = [
            pair.aliceAccount, pair.alice, pair.alice.ratchet, outbound, outbound.ratchet, sessionKey,
            Megolm.inbound(fromOutbound: outbound), pair.aliceAccount.identityKey, pair.aliceAccount.signingKey,
        ]

        // Act
        let rendered = values.flatMap(renderings).joined(separator: "\n")

        // Assert
        #expect(!rendered.isEmpty)
        #expect(secrets.allSatisfy { !rendered.contains(Base64.encode($0)) && !rendered.contains(Hex.string($0)) })
        #expect(secrets.allSatisfy { secret in !rendered.contains(secret.prefix(4).map(String.init).joined(separator: ", ")) })
    }
}
