import FabricAPI
import FabricJSON
import Testing

/// The values of the native `m.login.msisdn` stage: the typed number, where the code of the text goes, the resend
/// attempt and the `submit_url` request (spec `registration.yaml` `requestTokenToRegisterMSISDN`,
/// `request_token_response.yaml` `submit_url`, Identity Service `POST /validate/msisdn/submitToken`).
struct PhoneValidationTests {
    /// A typed number keeps its digits without surrounding space and an upper-cased two-letter country; a
    /// country that is not two letters, or no number, cannot be sent.
    @Test func typedPhoneNumberNeedsATwoLetterCountryAndANumber() throws {
        // Arrange
        let country = " gb "
        let digits = " 07700 900123\n"

        // Act
        let number = try PhoneNumber(country: country, number: digits)
        let threeLetters = Result { () throws(PhoneNumberError) in try PhoneNumber(country: "GBR", number: "1") }
        let numeric = Result { () throws(PhoneNumberError) in try PhoneNumber(country: "44", number: "1") }
        let accented = Result { () throws(PhoneNumberError) in try PhoneNumber(country: "ÉS", number: "1") }
        let empty = Result { () throws(PhoneNumberError) in try PhoneNumber(country: "US", number: "  ") }

        // Assert
        #expect(number.country == "GB")
        #expect(number.number == "07700 900123")
        #expect(threeLetters.failure == .countryNotTwoLetters)
        #expect(numeric.failure == .countryNotTwoLetters)
        #expect(accented.failure == .countryNotTwoLetters)
        #expect(empty.failure == .numberEmpty)
    }

    /// No `submit_url` means the server validates on its own; an `https` one, or `http` to a local host, takes the
    /// code; plain `http` to a public host, another scheme or a relative text is refused, so the code and the client
    /// secret never travel in clear over the internet.
    @Test func submitURLDecidesWhereTheCodeGoes() throws {
        // Arrange
        let secure = "https://id.example.org/_matrix/identity/v2/validate/msisdn/submitToken"
        let local = "http://127.0.0.1:8008/_matrix/client/unstable/add_threepid/msisdn/submit_token"

        // Act
        let absent = PhoneCodeDestination(submitURL: nil)
        let https = PhoneCodeDestination(submitURL: secure)
        let loopback = PhoneCodeDestination(submitURL: local)
        let publicHTTP = PhoneCodeDestination(submitURL: "http://id.example.org/submitToken")
        let otherScheme = PhoneCodeDestination(submitURL: "ftp://id.example.org/submitToken")
        let relative = PhoneCodeDestination(submitURL: "/submitToken")

        // Assert
        #expect(absent == .serverValidates)
        #expect(https == .submitURL(try EndpointURL(secure)))
        #expect(loopback == .submitURL(try EndpointURL(local)))
        #expect(publicHTTP == nil)
        #expect(otherScheme == nil)
        #expect(relative == nil)
    }

    /// A resend sends the next `send_attempt`, so the server texts again; the largest attempt stays put instead of
    /// trapping.
    @Test func resendSendsTheNextAttemptAndStopsAtTheLargest() throws {
        // Arrange
        let number = try PhoneNumber(country: "US", number: "2025550123")
        let session = ThreePidValidation(sid: "sid", clientSecret: "secret")

        // Act
        let second = PhoneValidation(number: number, session: session, sendAttempt: 1, code: .serverValidates).nextSendAttempt
        let last = PhoneValidation(number: number, session: session, sendAttempt: .max, code: .serverValidates).nextSendAttempt

        // Assert
        #expect(second == 2)
        #expect(last == .max)
    }

    /// The code goes as `{sid, client_secret, token}` in a POST to the absolute `submit_url` without an access token,
    /// and the answer's `success` decides.
    @Test func submitTokenPostsSessionSecretAndTokenToTheSubmitURL() throws {
        // Arrange
        let url = try EndpointURL("https://matrix.example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token")
        let endpoint = SubmitValidationToken(endpoint: url, request: ValidationTokenRequest(sid: "1234", clientSecret: "monkeys_are_GREAT", token: "atoken"))

        // Act
        let body: [UInt8]? =
            switch endpoint.body {
            case .json(let json): json.bytes
            case .none, .form, .file: nil
            }
        let accepted = try ValidationTokenResponse(json: try JSONDocument.parse(Array("{\"success\":true}".utf8)).root)
        let refused = try ValidationTokenResponse(json: try JSONDocument.parse(Array("{\"success\":false}".utf8)).root)

        // Assert
        #expect(endpoint.location == .absolute(url))
        #expect(SubmitValidationToken.method == .post)
        #expect(SubmitValidationToken.auth == .none)
        #expect(SubmitValidationToken.operation == .submitValidationToken)
        #expect(!SubmitValidationToken.operation.isSpecOperation)
        #expect(body.map { String(decoding: $0, as: UTF8.self) } == "{\"sid\":\"1234\",\"client_secret\":\"monkeys_are_GREAT\",\"token\":\"atoken\"}")
        #expect(accepted.success)
        #expect(!refused.success)
    }
}

extension Result {
    /// The failure, or `nil` for a success.
    fileprivate var failure: Failure? {
        switch self {
        case .success: nil
        case .failure(let error): error
        }
    }
}
