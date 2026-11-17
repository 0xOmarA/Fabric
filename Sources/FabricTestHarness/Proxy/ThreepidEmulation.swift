internal import FabricCore
internal import FabricJSON

/// The signed-out password reset the fault proxy plays for one account in front of tuwunel
/// (`Tests/Peers/proxy/threepid.py`, ES 1.13.3): tuwunel sends no mail or text and does not serve the unauthenticated
/// `POST /account/password`, so the proxy answers the reset token request with a validation session, serves the code
/// submission at a `submit_url` on its own address, answers the unauthenticated change with the identity stage, and
/// once that stage presents a validated session changes the password on tuwunel with the account's own token and
/// current password. The old password then really fails and the new one really signs in.
///
/// ```swift
/// try await proxy.emulateThreepidReset(ThreepidResetEmulation(medium: .email, address: "alice@example.org", account: alice, link: .followed))
/// ```
package struct ThreepidResetEmulation: Sendable, Equatable {
    /// Which token request and stage the emulation serves.
    package enum Medium: String, Sendable, Equatable {
        /// `/account/password/email/requestToken` and `m.login.email.identity`.
        case email
        /// `/account/password/msisdn/requestToken` and `m.login.msisdn`.
        case msisdn
    }

    /// Whether the link counts as followed once sent.
    package enum Link: String, Sendable, Equatable {
        /// At once: the reset can complete without `FaultProxy.followThreepidLink()`.
        case followed
        /// Only after `FaultProxy.followThreepidLink()` (or an accepted code).
        case pending
    }

    /// The medium.
    package let medium: Medium
    /// The email address or the phone number (as the request's `phone_number`) the account holds.
    package let address: String
    /// The account whose password changes.
    package let account: TestAccount
    /// Whether the link counts as followed once sent.
    package let link: Link
    /// The code the `submit_url` accepts; with it the token answer names a `submit_url` on the proxy's address.
    package let code: String?

    /// An emulation for `account` reached at `address` by `medium`.
    package init(medium: Medium, address: String, account: TestAccount, link: Link, code: String? = nil) {
        self.medium = medium
        self.address = address
        self.account = account
        self.link = link
        self.code = code
    }

    /// The `emulate_threepid` arguments.
    var arguments: JSONObject {
        JSONObject(
            members: [
                JSONObject.Member(key: "medium", value: .string(medium.rawValue)),
                JSONObject.Member(key: "address", value: .string(address)),
                JSONObject.Member(key: "user", value: .string(account.userID.rawValue)),
                JSONObject.Member(key: "token", value: .string(account.accessToken)),
                JSONObject.Member(key: "password", value: .string(account.password)),
                JSONObject.Member(key: "link", value: .string(link.rawValue)),
                code.map { JSONObject.Member(key: "code", value: .string($0)) },
            ].compactMap { $0 })
    }
}

/// What the client sent to the emulated reset.
package struct ThreepidResetObservations: Sendable, Equatable {
    /// One code submission.
    package struct Submission: Sendable, Equatable {
        /// The `token` member as received.
        package let token: String
        /// Whether the request carried an access token.
        package let authorized: Bool
        /// The body's member names, sorted.
        package let keys: [String]
    }

    /// How many validation sessions the token requests opened.
    package let sessions: Int
    /// The code submissions, in order.
    package let submissions: [Submission]
    /// The status tuwunel gave each password change the emulation made, in order.
    package let changes: [Int]
    /// The sorted member names of each password change sent without `auth`, in order: each reset's first attempt.
    package let withoutAuth: [[String]]
    /// The messages the emulation sent, in order, each as the index of its session (0 for the first session opened):
    /// `[0, 0]` is one session sent twice (a resend), `[0, 1]` two sessions.
    package let sends: [Int]
}

extension FaultProxy {
    /// Makes the proxy play the signed-out password reset of `emulation`'s account.
    package func emulateThreepidReset(_ emulation: ThreepidResetEmulation) async throws(HarnessFailure) {
        _ = try await host.send("emulate_threepid", to: listener, emulation.arguments)
    }

    /// Validates every session of the emulated reset, as following its link would (with `onlyTheFirst`, only the first
    /// session's, as a person opening the first of two mails); returns how many.
    @discardableResult
    package func followThreepidLink(onlyTheFirst: Bool = false) async throws(HarnessFailure) -> Int {
        let result = try await host.send("threepid_follow_link", to: listener, onlyTheFirst ? ["only": "first"] : [:])
        do {
            return try result.decode(Int.self, at: "validated")
        } catch {
            throw .malformed(what: "threepid_follow_link result", reason: "\(error)")
        }
    }

    /// What the client sent to the emulated reset so far.
    package func threepidObservations() async throws(HarnessFailure) -> ThreepidResetObservations {
        let result = try await host.send("threepid_state", to: listener)
        do {
            return ThreepidResetObservations(
                sessions: try result.decode(Int.self, at: "sessions"),
                submissions: try result.member("submissions").elements().map { element throws(JSONDecodingError) in
                    ThreepidResetObservations.Submission(
                        token: try element.decode(String.self, at: "token"), authorized: try element.decode(Bool.self, at: "authorized"),
                        keys: try element.decode([String].self, at: "keys"))
                },
                changes: try result.member("changes").elements().map { element throws(JSONDecodingError) in
                    try element.decode(Int.self, at: "status")
                },
                withoutAuth: try result.decode([[String]].self, at: "without_auth"), sends: try result.decode([Int].self, at: "sends"))
        } catch {
            throw .malformed(what: "threepid_state result", reason: "\(error)")
        }
    }
}
