import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The Matrix error codes and what the typed kinds read from an error body.
struct ErrorKindTests {
    /// Every error code the specification mentions (read by Python from the prose and OpenAPI files, minus
    /// the placeholder of its error-format example) is one of 52, each decodes to its own typed kind that
    /// reports the same code, and `M_UNKNOWN_POS` is added by the design; a namespaced code the specification
    /// does not define is kept verbatim.
    @Test func errorCodeSetMatchesSpec() throws {
        // Arrange
        let output = try SpecFixtures.runPython(Self.codeScanner, arguments: [try SpecFixtures.specDirectory().path(percentEncoded: false)])
        #expect(output.status == 0, "\(output.standardError)")
        let specCodes = try JSONDocument.parse(output.standardOutput).root.decode([String].self)
        let fixture = try SpecFixtures.document("error-codes.json").root
        let payloads = Self.payloadMembers

        // Act
        let kinds = try (specCodes + ["M_UNKNOWN_POS"]).map { code -> MatrixErrorKind in
            let body = "{\"errcode\":\"\(code)\"\(payloads[code] ?? "")}"
            return try MatrixErrorBody(json: try JSONDocument.parse(Array(body.utf8)).root).kind
        }
        let custom = try MatrixErrorBody(json: try JSONDocument.parse(Array("{\"errcode\":\"com.example.custom\"}".utf8)).root).kind

        // Assert
        #expect(specCodes.count == 52)
        #expect(Set(try fixture.decode([String].self, at: "specCodes")) == Set(specCodes))
        #expect(try fixture.decode([String].self, at: "designCodes") == ["M_UNKNOWN_POS"])
        #expect(kinds.map(\.specCode) == (specCodes + ["M_UNKNOWN_POS"]).map { Optional($0) })
        #expect(Set(kinds).count == 53)
        #expect(custom == .unrecognizedCode(try ErrorCode("com.example.custom")))
        #expect(custom.specCode == "com.example.custom")
    }

    /// `M_UNKNOWN_TOKEN` keeps the `soft_logout` flag and treats an absent flag as the spec default `false`.
    @Test func unknownTokenReadsSoftLogoutWithHardAsDefault() throws {
        // Arrange
        let soft = "{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"Soft logged out\",\"soft_logout\":true}"
        let hard = "{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"Gone\",\"soft_logout\":false}"
        let absent = "{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"Gone\"}"

        // Act
        let kinds = try [soft, hard, absent].map { try Self.body($0).kind }

        // Assert
        #expect(kinds == [.unknownToken(.soft), .unknownToken(.hard), .unknownToken(.hard)])
    }

    /// A rate-limit error takes its delay from the `Retry-After` header first, then `retry_after_ms`, and
    /// is `notGiven` when the server named none.
    @Test func limitExceededPrefersHeaderThenBodyDelay() throws {
        // Arrange
        let withBody = "{\"errcode\":\"M_LIMIT_EXCEEDED\",\"error\":\"Too many requests\",\"retry_after_ms\":2000}"
        let without = "{\"errcode\":\"M_LIMIT_EXCEEDED\"}"

        // Act
        let headerWins = try Self.body(withBody, retryAfterHeader: .seconds(7)).kind
        let bodyOnly = try Self.body(withBody).kind
        let none = try Self.body(without).kind

        // Assert
        #expect(headerWins == .limitExceeded(retryAfter: .header(.seconds(7))))
        #expect(bodyOnly == .limitExceeded(retryAfter: .body(.milliseconds(2000))))
        #expect(none == .limitExceeded(retryAfter: .notGiven))
        #expect(RetryDelay.body(.milliseconds(2000)).duration == .seconds(2))
        #expect(RetryDelay.notGiven.duration == nil)
    }

    /// The payloads of the other coded errors come out typed: the room version the server does not
    /// support, the backup version a key upload must use, and the contact of a resource limit.
    @Test func payloadCodesCarryTheirMembers() throws {
        // Arrange
        let incompatible = "{\"errcode\":\"M_INCOMPATIBLE_ROOM_VERSION\",\"room_version\":\"11\"}"
        let backup = "{\"errcode\":\"M_WRONG_ROOM_KEYS_VERSION\",\"current_version\":\"42\"}"
        let limit = "{\"errcode\":\"M_RESOURCE_LIMIT_EXCEEDED\",\"admin_contact\":\"mailto:admin@example.org\",\"limit_type\":\"monthly_active_user\"}"

        // Act
        let kinds = try [incompatible, backup, limit].map { try Self.body($0).kind }

        // Assert
        #expect(kinds[0] == .incompatibleRoomVersion(try RoomVersionId("11")))
        #expect(kinds[1] == .wrongRoomKeysVersion(current: try BackupVersionID("42")))
        #expect(kinds[2] == .resourceLimitExceeded(adminContact: UserText("mailto:admin@example.org")))
    }

    /// A body without `errcode` is not a Matrix error, so reading it fails with the missing key and the
    /// classifier can fall back to `noMatrixBody`.
    @Test func bodyWithoutErrcodeFailsOnTheMissingKey() throws {
        // Arrange
        let view = try JSONDocument.parse(Array("{\"error\":\"html page\"}".utf8)).root

        // Act
        let failure = #expect(throws: JSONDecodingError.self) { try MatrixErrorBody(json: view) }

        // Assert
        #expect(failure?.failure == .missingKey("errcode"))
    }

    /// Re-encoding an error body gives back the code, the message and every other member.
    @Test func errorBodyReencodesWithItsOtherMembers() throws {
        // Arrange
        let text = "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"You are not in the room\",\"extra\":{\"a\":1}}"

        // Act
        let body = try Self.body(text)
        let encoded = body.jsonValue()

        // Assert
        #expect(SpecFixtures.normalised(encoded) == SpecFixtures.normalised(try JSONDocument.parse(Array(text.utf8)).root.value()))
        #expect(body.kind == .forbidden)
        #expect(body.errcode.rawValue == "M_FORBIDDEN")
    }

    /// The members the five payload codes need so they decode into their payload case.
    private static let payloadMembers = [
        "M_INCOMPATIBLE_ROOM_VERSION": ",\"room_version\":\"11\"", "M_WRONG_ROOM_KEYS_VERSION": ",\"current_version\":\"1\"",
        "M_RESOURCE_LIMIT_EXCEEDED": ",\"admin_contact\":\"mailto:a@example.org\"",
    ]

    /// Reads an error body from text.
    private static func body(_ text: String, retryAfterHeader: Duration? = nil) throws -> MatrixErrorBody {
        try MatrixErrorBody(json: try JSONDocument.parse(Array(text.utf8)).root, retryAfterHeader: retryAfterHeader)
    }

    /// Every `M_*` code of the Client-Server prose and OpenAPI files, minus the example placeholder.
    private static let codeScanner = """
        import glob, json, os, re, sys

        root = sys.argv[1]
        files = glob.glob(os.path.join(root, 'content/client-server-api/**/*.md'), recursive=True)
        files += glob.glob(os.path.join(root, 'data/api/client-server/**/*.yaml'), recursive=True)
        codes = set()
        for path in files:
            with open(path, encoding='utf-8') as handle:
                codes.update(re.findall(r'M_[A-Z_]+', handle.read()))
        codes.discard('M_EXAMPLE_ERROR')
        json.dump(sorted(codes), sys.stdout)
        """
}
