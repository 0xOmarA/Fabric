import FabricAPI
import FabricJSON
import Foundation
import Testing

/// The error codes the Identity Service API adds to the Client-Server ones (identity-service-api.md and
/// `data/api/identity`, ES 1.2.8): each is a typed kind of `MatrixErrorKind`, never an unrecognised code.
struct IdentityErrorCodeTests {
    /// Every `M_*` code of the identity prose and OpenAPI files that the Client-Server files do not name (read by
    /// Python) is in the fixture's `identityCodes`, among them the terms, session, address and pepper codes the
    /// identity session and lookup act on, and each decodes to its own typed kind reporting the same code.
    @Test func identityErrorCodesAreTypedKinds() throws {
        // Arrange
        let output = try SpecFixtures.runPython(Self.codeScanner, arguments: [try SpecFixtures.specDirectory().path(percentEncoded: false)])
        #expect(output.status == 0, "\(output.standardError)")
        let identityCodes = try JSONDocument.parse(output.standardOutput).root.decode([String].self)
        let fixture = try SpecFixtures.document("error-codes.json").root

        // Act
        let kinds = try identityCodes.map { code -> MatrixErrorKind in
            try MatrixErrorBody(json: try JSONDocument.parse(Array("{\"errcode\":\"\(code)\"}".utf8)).root).kind
        }

        // Assert
        #expect(Set(try fixture.decode([String].self, at: "identityCodes")) == Set(identityCodes))
        #expect(
            Set(identityCodes).isSuperset(of: [
                "M_TERMS_NOT_SIGNED", "M_SESSION_NOT_VALIDATED", "M_NO_VALID_SESSION", "M_SESSION_EXPIRED", "M_INVALID_EMAIL",
                "M_EMAIL_SEND_ERROR", "M_INVALID_ADDRESS", "M_SEND_ERROR", "M_INVALID_PEPPER",
            ]))
        #expect(kinds.map(\.specCode) == identityCodes.map { Optional($0) })
        #expect(Set(kinds).count == identityCodes.count)
        #expect(kinds.allSatisfy { if case .unrecognizedCode = $0 { false } else { true } })
        #expect(kinds.contains(.termsNotSigned))
        #expect(kinds.contains(.invalidPepper))
    }

    /// The codes of the identity files minus those of the Client-Server files, as Python reads them.
    private static let codeScanner = """
        import glob, json, os, re, sys

        root = sys.argv[1]
        def codes(files):
            found = set()
            for path in files:
                with open(path) as handle:
                    found.update(re.findall(r'M_[A-Z_]+', handle.read()))
            return found
        client = codes(glob.glob(os.path.join(root, 'content/client-server-api/**/*.md'), recursive=True)
                       + glob.glob(os.path.join(root, 'data/api/client-server/**/*.yaml'), recursive=True))
        identity = codes([os.path.join(root, 'content/identity-service-api.md')]
                         + glob.glob(os.path.join(root, 'data/api/identity/**/*.yaml'), recursive=True))
        json.dump(sorted(identity - client - {'M_EXAMPLE_ERROR'}), sys.stdout)
        """
}
