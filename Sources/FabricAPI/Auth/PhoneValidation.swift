internal import Foundation

/// A phone number as `POST /register/msisdn/requestToken` takes it: the number as the user typed it and the
/// country it is dialled from, which the server parses it against.
package struct PhoneNumber: Sendable, Hashable {
    /// The two-letter upper-case ISO 3166-1 alpha-2 country code.
    package let country: String
    /// The number, without surrounding white space.
    package let number: String

    /// Validates a typed number: the country is two ASCII letters (upper-cased here), the number is not empty.
    package init(country: String, number: String) throws(PhoneNumberError) {
        let code = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.utf8.count == 2, code.utf8.allSatisfy({ (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }) else {
            throw .countryNotTwoLetters
        }
        let digits = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty else {
            throw .numberEmpty
        }
        self.country = code
        self.number = digits
    }
}

/// Why a typed phone number cannot be sent.
package enum PhoneNumberError: Error, Sendable, Hashable {
    /// The country is not a two-letter code.
    case countryNotTwoLetters
    /// No number was typed.
    case numberEmpty
}

/// How the user completes a text message's validation, read from the `submit_url` of its session: the address
/// itself lives only in the session (`ThreePidValidation.submitURL`), so it is never stored twice and nothing here
/// can carry an address that was not checked; the code goes there only through FabricAccount's
/// `ValidationTokens.submit(token:for:hosts:trace:)`, which admits a host by `ValidationHosts` before it sends.
package enum PhoneCodeDestination: Sendable, Hashable {
    /// The user types the code of the text message, which Fabric posts to the session's `submit_url`.
    case submitURL
    /// No `submit_url`: the server validates the number without the client, so the user follows the text
    /// message and confirms.
    case serverValidates
}

/// A phone validation the executor started: the number, the session the server opened for it (with the answer's
/// `submit_url`, when it named one) and the `send_attempt` of the last text.
package struct PhoneValidation: Sendable, Hashable {
    /// The number the text went to.
    package let number: PhoneNumber
    /// The session ID, the client secret and the `submit_url` of the token request.
    package let session: ThreePidValidation
    /// The `send_attempt` of the last token request; a resend sends the next one with the same secret.
    package let sendAttempt: Int64

    /// A pending validation.
    package init(number: PhoneNumber, session: ThreePidValidation, sendAttempt: Int64) {
        self.number = number
        self.session = session
        self.sendAttempt = sendAttempt
    }

    /// How the user completes it: type the code when the session names a `submit_url`, otherwise follow the text.
    package var code: PhoneCodeDestination {
        session.submitURL == nil ? .serverValidates : .submitURL
    }

    /// The `send_attempt` of a resend: one more than the last, so the server sends another text (it sends
    /// one only for an attempt greater than any it saw for the number and secret). At the largest value it
    /// stays there; the server then sends nothing, which the user sees as no new text.
    package var nextSendAttempt: Int64 {
        let (next, overflowed) = sendAttempt.addingReportingOverflow(1)
        return overflowed ? sendAttempt : next
    }
}

/// How the `m.login.msisdn` stage of an operation is completed.
package enum PhoneStage: Sendable, Hashable {
    /// In the spec fallback page: the operation cannot request a phone token (only registration can), the server
    /// refused the medium (`M_THREEPID_MEDIUM_NOT_SUPPORTED`), or it named a `submit_url` that is malformed or on a
    /// host `ValidationHosts` does not admit. A number in use or denied does not come here; it is asked for again
    /// (`native`).
    case fallbackPage
    /// Natively: ask for a number, request a token for it, then take the code.
    case native
    /// Natively, with a text sent: wait for the code or the confirmation.
    case validating(PhoneValidation)
}
