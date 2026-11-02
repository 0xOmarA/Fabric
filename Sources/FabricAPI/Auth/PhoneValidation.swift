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

/// Where the code of a text message goes, from the `submit_url` of the token request's answer.
package enum PhoneCodeDestination: Sendable, Hashable {
    /// The client posts the code the user types to this address (`submit_url`).
    case submitURL(EndpointURL)
    /// No `submit_url`: the server validates the number without the client, so the user follows the text
    /// message and confirms.
    case serverValidates

    /// The destination `submitURL` names, or `nil` when it names an address Fabric does not send a code to: not
    /// an absolute `http` or `https` URL, or plain `http` to a host outside the local network (the code and the
    /// client secret never travel in clear over the internet, as N11 decides for homeservers).
    package init?(submitURL: String?) {
        guard let submitURL else {
            self = .serverValidates
            return
        }
        guard let url = try? EndpointURL(submitURL), let components = URLComponents(string: url.text),
            let host = components.host, !host.isEmpty
        else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "https":
            self = .submitURL(url)
        case "http" where HostClassifier.isLocal(host: host):
            self = .submitURL(url)
        default:
            return nil
        }
    }
}

/// A phone validation the executor started: the number, the session the server opened for it, the
/// `send_attempt` of the last text and where the code goes.
package struct PhoneValidation: Sendable, Hashable {
    /// The number the text went to.
    package let number: PhoneNumber
    /// The session ID and the client secret of the token request.
    package let session: ThreePidValidation
    /// The `send_attempt` of the last token request; a resend sends the next one with the same secret.
    package let sendAttempt: Int64
    /// Where the code goes.
    package let code: PhoneCodeDestination

    /// A pending validation.
    package init(number: PhoneNumber, session: ThreePidValidation, sendAttempt: Int64, code: PhoneCodeDestination) {
        self.number = number
        self.session = session
        self.sendAttempt = sendAttempt
        self.code = code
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
    /// refused the medium (`M_THREEPID_MEDIUM_NOT_SUPPORTED`), or it named a `submit_url` Fabric does not send a
    /// code to. A number in use or denied does not come here; it is asked for again (`native`).
    case fallbackPage
    /// Natively: ask for a number, request a token for it, then take the code.
    case native
    /// Natively, with a text sent: wait for the code or the confirmation.
    case validating(PhoneValidation)
}
