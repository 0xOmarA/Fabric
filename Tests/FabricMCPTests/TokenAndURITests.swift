import CryptoKit
import FabricMCP
import Foundation
import Testing

extension FabricMCPSuite {
    /// AA-T5 (the sealing part) and AA-T25 (agent access 4.8, 9).
    @Suite struct TokenAndURITests {
        /// A token opens only under its own key, binding and prefix; a flipped bit anywhere fails; a key derived again
        /// from the same secret (an agent restart: the key comes from the account's sealing key, 4.8) still opens it.
        /// Event-cursor epochs and per-client bindings are built over this by the framework (W12.7b for page cursors, W12.7d for event cursors).
        @Test func tokensAreSealedBoundAndSurviveRestart() throws {
            // Arrange
            let secret = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
            let derive = { (secret: SymmetricKey) in
                HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: Data("fabric.agentAccess.token.v1".utf8), outputByteCount: 32)
            }
            let binding = Data("client-a|account-1|page|store-9".utf8)
            let token = try SealedToken.seal(Data("position 42".utf8), key: derive(secret), binding: binding, prefix: .pageCursor)
            var flipped = Array(token.text.utf8)
            flipped[flipped.count / 2] = flipped[flipped.count / 2] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")

            // Act
            let afterRestart = try SealedToken(text: token.text).open(key: derive(secret), binding: binding, prefix: .pageCursor)
            let otherClient = Result { try token.open(key: derive(secret), binding: Data("client-b|account-1|page|store-9".utf8), prefix: .pageCursor) }
            let otherStore = Result { try token.open(key: derive(secret), binding: Data("client-a|account-1|page|store-8".utf8), prefix: .pageCursor) }
            let otherPrefix = Result { try token.open(key: derive(secret), binding: binding, prefix: .eventCursor) }
            let otherKey = Result { try token.open(key: SymmetricKey(size: .bits256), binding: binding, prefix: .pageCursor) }
            let tampered = Result { try SealedToken(text: String(decoding: flipped, as: UTF8.self)).open(key: derive(secret), binding: binding, prefix: .pageCursor) }

            // Assert
            #expect(token.text.hasPrefix("c1."))
            #expect(afterRestart == Data("position 42".utf8))
            for failed in [otherClient, otherStore, otherPrefix, otherKey, tampered] {
                #expect(throws: TokenFault.invalid) { try failed.get() }
            }
            #expect(!token.text.contains("position"))
        }

        /// Every URI Fabric builds is RFC 6570 simple expansion of its parameters; lower-case hex and characters a
        /// client left unencoded decode to the same canonical URI; an alias is refused where a room ID is required.
        @Test func resourceUrisAreCanonical() throws {
            // Arrange
            let template = try URITemplate(
                "fabric://account/{account}/conversation/{conversation}", rules: ["account": .sigil("@"), "conversation": .sigil("!")])
            let events = try URITemplate("fabric://account/{account}/events{?after}", rules: ["account": .sigil("@")])
            let values = ["account": "@alice:example.org", "conversation": "!abc:example.org"]
            let equivalents = [
                "fabric://account/%40alice%3aexample.org/conversation/%21abc%3Aexample.org",
                "fabric://account/@alice:example.org/conversation/!abc:example.org",
                "fabric://account/%40alice%3Aexample%2Eorg/conversation/!abc%3aexample.org",
            ]

            // Act
            let built = try template.expand(values)
            let canonicals = try equivalents.map { try template.canonical($0) }
            let alias = Result { try template.canonical("fabric://account/%40alice%3Aexample.org/conversation/%23room%3Aexample.org") }
            let aliasExpansion = Result { try template.expand(["account": "@alice:example.org", "conversation": "#room:example.org"]) }
            let withCursor = try events.expand(["account": "@alice:example.org", "after": "e1.x/y+z"])
            let withoutCursor = try events.expand(["account": "@alice:example.org"])
            let matched = try events.match(withCursor)

            // Assert
            #expect(built == "fabric://account/%40alice%3Aexample.org/conversation/%21abc%3Aexample.org")
            #expect(canonicals == Array(repeating: built, count: equivalents.count))
            #expect(throws: URITemplateFault.refusedValue) { try alias.get() }
            #expect(throws: URITemplateFault.refusedValue) { try aliasExpansion.get() }
            #expect(withCursor == "fabric://account/%40alice%3Aexample.org/events?after=e1.x%2Fy%2Bz")
            #expect(withoutCursor == "fabric://account/%40alice%3Aexample.org/events")
            #expect(matched == ["account": "@alice:example.org", "after": "e1.x/y+z"])
        }
    }
}
