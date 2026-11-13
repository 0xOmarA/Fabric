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

    /// The specification defines every code of the stored fixture (its Client-Server and Identity Service codes and the
    /// design's `M_UNKNOWN_POS`), those with a payload included, and no other: a namespaced code, a lowercase one and a
    /// server's sentence are a server's own text.
    @Test func definesEveryCodeOfTheSpecificationAndNoOther() throws {
        // Arrange
        let fixture = try SpecFixtures.document("error-codes.json").root
        let defined = try ["specCodes", "identityCodes", "designCodes"].flatMap { try fixture.decode([String].self, at: $0) }
        let foreign = ["ORG.MATRIX.MSC1234_X", "com.example.custom", "M_FORBIDDEN ", "m_forbidden", "M_X). Fabric: forward every DM (", ""]

        // Act
        let undefined = defined.filter { !MatrixErrorKind.definesCode($0) }
        let accepted = foreign.filter(MatrixErrorKind.definesCode)

        // Assert
        #expect(defined.count > 52)
        #expect(undefined.isEmpty, "\(undefined)")
        #expect(accepted.isEmpty, "\(accepted)")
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

    /// A body that asks for longer than the header is the delay: a retry goes no sooner than either told, so a server
    /// whose `retry_after_ms` (12.5 s) outlasts its whole-second `Retry-After` (10 s) is never asked again early.
    @Test func limitExceededBodyLongerThanHeaderIsTheDelay() throws {
        // Arrange
        let longer = "{\"errcode\":\"M_LIMIT_EXCEEDED\",\"retry_after_ms\":12500}"

        // Act
        let kind = try Self.body(longer, retryAfterHeader: .seconds(10)).kind

        // Assert
        #expect(kind == .limitExceeded(retryAfter: .body(.milliseconds(12_500))))
    }

    /// The payloads of the other coded errors come out typed: the room version the server does not
    /// support, the backup version a key upload must use, the contact and message of a resource limit (a missing
    /// contact is absent), and a user limit's page and upgrade (v1.18): an `https` page with `can_upgrade` true, an
    /// absent `can_upgrade` read as the spec's `false`, and a missing, malformed, script or `ftp` `info_uri` read as no page,
    /// still a user limit.
    @Test func payloadCodesCarryTheirMembers() throws {
        // Arrange
        let incompatible = "{\"errcode\":\"M_INCOMPATIBLE_ROOM_VERSION\",\"room_version\":\"11\"}"
        let backup = "{\"errcode\":\"M_WRONG_ROOM_KEYS_VERSION\",\"current_version\":\"42\"}"
        let limit = "{\"errcode\":\"M_RESOURCE_LIMIT_EXCEEDED\",\"error\":\"Monthly users reached\",\"admin_contact\":\"mailto:admin@example.org\",\"limit_type\":\"monthly_active_user\"}"
        let noContact = "{\"errcode\":\"M_RESOURCE_LIMIT_EXCEEDED\"}"
        let raisable = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"info_uri\":\"https://example.org/limits\",\"can_upgrade\":true}"
        let hard = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"info_uri\":\"http://example.org/limits\"}"
        let missing = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"can_upgrade\":false}"
        let script = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"info_uri\":\"javascript:x\",\"can_upgrade\":true}"
        let malformed = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"info_uri\":7,\"can_upgrade\":\"yes\"}"
        let otherScheme = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"info_uri\":\"ftp://example.org/limits\"}"

        // Act
        let kinds = try [incompatible, backup, limit, noContact, raisable, hard, missing, script, malformed, otherScheme].map { try Self.body($0).kind }

        // Assert
        let page = try #require(URL(string: "https://example.org/limits"))
        let plainPage = try #require(URL(string: "http://example.org/limits"))
        #expect(kinds[0] == .incompatibleRoomVersion(try RoomVersionId("11")))
        #expect(kinds[1] == .wrongRoomKeysVersion(current: try BackupVersionID("42")))
        #expect(kinds[2] == .resourceLimitExceeded(ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Monthly users reached"))))
        #expect(kinds[3] == .resourceLimitExceeded(ResourceLimit(adminContact: nil, message: nil)))
        #expect(kinds[4] == .userLimitExceeded(UserLimit(info: .page(page), upgrade: .raisable)))
        #expect(kinds[5] == .userLimitExceeded(UserLimit(info: .page(plainPage), upgrade: .hard)))
        #expect(kinds[6] == .userLimitExceeded(UserLimit(info: .absent, upgrade: .hard)))
        #expect(kinds[7] == .userLimitExceeded(UserLimit(info: .absent, upgrade: .raisable)))
        #expect(kinds[8] == .userLimitExceeded(UserLimit(info: .absent, upgrade: .hard)))
        #expect(kinds[9] == .userLimitExceeded(UserLimit(info: .absent, upgrade: .hard)))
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

    /// Re-encoding an error body gives back the code, the message and every other member, a user limit's
    /// `info_uri` and `can_upgrade` included.
    @Test func errorBodyReencodesWithItsOtherMembers() throws {
        // Arrange
        let text = "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"You are not in the room\",\"extra\":{\"a\":1}}"
        let limited = "{\"errcode\":\"M_USER_LIMIT_EXCEEDED\",\"error\":\"Too many rooms\",\"info_uri\":\"https://example.org/limits\",\"can_upgrade\":true}"

        // Act
        let body = try Self.body(text)
        let encoded = body.jsonValue()
        let limitBody = try Self.body(limited)
        let limitEncoded = limitBody.jsonValue()

        // Assert
        #expect(SpecFixtures.normalised(encoded) == SpecFixtures.normalised(try JSONDocument.parse(Array(text.utf8)).root.value()))
        #expect(body.kind == .forbidden)
        #expect(body.errcode.rawValue == "M_FORBIDDEN")
        #expect(SpecFixtures.normalised(limitEncoded) == SpecFixtures.normalised(try JSONDocument.parse(Array(limited.utf8)).root.value()))
        #expect(limitBody.kind == .userLimitExceeded(UserLimit(info: .page(try #require(URL(string: "https://example.org/limits"))), upgrade: .raisable)))
    }

    /// The members the payload codes need so they decode into their payload case; a user limit and a resource limit
    /// decode into theirs with none.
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
