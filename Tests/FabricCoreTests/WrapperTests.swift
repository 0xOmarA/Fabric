import FabricCore
import Foundation
import Testing

/// Secret and user-text wrappers print nothing (backbone 7.3, F14; C63).
struct WrapperTests {
    /// A value that carries a wrapper the way an error or enum payload would.
    private enum Carrier: Error {
        /// A credential payload.
        case credential(AccessToken)
        /// A user-text payload.
        case text(UserText)
    }

    /// Every indirect way a value can turn into text: description, interpolation, debug description,
    /// `dump`, and nesting inside an array and an enum payload.
    private func renderings(_ value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), "\(value)", String(reflecting: value), dumped, "\([value])"]
    }

    /// Weaker oracle: Swift's own printing paths (`String(describing:)`, interpolation, `dump`, reflection)
    /// are the counterpart; a marker secret must appear in none of them (C63).
    @Test func wrappersPrintNothing() throws {
        // Arrange
        let marker = "s3cr3t-marker-7f2c"
        let values: [Any] = [
            AccessToken(marker), RefreshToken(marker), OAuthClientSecret(marker), Passphrase(marker), RecoveryKeyText(marker),
            UserText(marker), SecretBytes(Array(marker.utf8)), Carrier.credential(AccessToken(marker)), Carrier.text(UserText(marker)),
        ]

        // Act
        let rendered = values.flatMap(renderings)

        // Assert
        #expect(rendered.count == 45)
        #expect(rendered.allSatisfy { !$0.contains(marker) })
        #expect(rendered.allSatisfy { !$0.contains(Array(marker.utf8).map(String.init).joined(separator: ", ")) })
        #expect(String(describing: AccessToken(marker)).contains("AccessToken"))
    }

    /// The allowlisted reveal accessors (lint L5) return exactly the wrapped value, so code that legitimately
    /// needs the secret gets it unchanged.
    @Test func revealAccessorsReturnTheWrappedValueOnly() throws {
        // Arrange
        let bytes: [UInt8] = [1, 2, 3, 250]
        let secret = SecretBytes(bytes)

        // Act
        let revealed = secret.withSecretBytes { $0 }
        let text = UserText("hello").revealForDisplay()
        let header = AccessToken("token").revealForAuthorizationHeader()

        // Assert
        #expect(revealed == bytes)
        #expect(secret.count == 4)
        #expect(text == "hello")
        #expect(header == "token")
    }
}
