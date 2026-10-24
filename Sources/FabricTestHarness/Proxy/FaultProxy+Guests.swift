internal import FabricJSON

/// The proxy's guest rules (`Tests/Peers/proxy/guest_rules.py`, EI 1.36, ES 1.13.3): `guest_strict`, the proxy's own
/// oracle of `guest_access.md` built from the spec copy, and the upgrade emulation that makes tuwunel, which refuses an
/// upgrade (EI T7), perform one.
///
/// ```swift
/// try await proxy.enableGuestStrict()
/// try await proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: try await instance.admin(), registrationToken: instance.registrationToken)
/// #expect(try await proxy.counters().guestForbidden == 0)
/// ```
extension FaultProxy {
    /// Turns `guest_strict` on: a request carrying a guest token (learned from guest registrations, and `tokens`) that is
    /// not an entry of the module's list for the advertised versions is answered 403 `M_GUEST_ACCESS_FORBIDDEN` and
    /// counted; returns the number of entries the proxy read from the module.
    @discardableResult
    package func enableGuestStrict(tokens: [String] = []) async throws(HarnessFailure) -> Int {
        let result = try await peer.send(
            "guest_strict", ["enabled": .bool(true), "tokens": .array(tokens.map { .string($0) })])
        return try Self.decodedGuest("guest_strict result") { () throws(JSONDecodingError) in try result.decode(Int.self, at: "entries") }
    }

    /// Makes the proxy answer a guest's upgrade request (`POST /register` with `guest_access_token`) as `answer` says, the
    /// guest's old token treated as `oldToken` says; `operator` is the admin whose token sets the password
    /// (`reset_password`, EI T8) and `registrationToken` the token the emulated UIA stage asks for.
    package func emulateGuestUpgrade(
        _ answer: GuestUpgradeAnswer, oldToken: GuestOldToken, operator: TestAccount, registrationToken: String
    ) async throws(HarnessFailure) {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "answer", value: .string(answer.wire)),
            JSONObject.Member(key: "old_token", value: .string(oldToken.wire)),
            JSONObject.Member(key: "operator_token", value: .string(`operator`.accessToken)),
            JSONObject.Member(key: "registration_token", value: .string(registrationToken)),
        ]
        if case .refused(let errcode) = answer {
            members.append(JSONObject.Member(key: "errcode", value: .string(errcode)))
        }
        _ = try await peer.send("guest_upgrade", .object(JSONObject(members: members)))
    }

    /// Ends the upgrade emulation: upgrade requests reach tuwunel again.
    package func stopEmulatingGuestUpgrade() async throws(HarnessFailure) {
        _ = try await peer.send("clear_guest_upgrade", .object(JSONObject()))
    }

    /// The guest tokens the proxy knows and the tokens it answers 401.
    package func guestState() async throws(HarnessFailure) -> ProxyGuestState {
        let result = try await peer.send("guest_state", .object(JSONObject()))
        return try Self.decodedGuest("guest_state result") { () throws(JSONDecodingError) in
            ProxyGuestState(
                forbidden: try result.decode(Int.self, at: "guest_forbidden"),
                guestTokens: try result.decode([String].self, at: "guest_tokens"),
                revokedTokens: try result.decode([String].self, at: "revoked_tokens"))
        }
    }

    /// Decodes a guest command's result, reporting a malformed one as the harness's failure.
    private static func decodedGuest<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: String(describing: error))
        }
    }
}

/// How the emulation answers an upgrade (EI 1.36 outcomes).
package enum GuestUpgradeAnswer: Sendable, Equatable {
    /// Same user, same device.
    case inPlace
    /// Same user, a new device.
    case anotherDevice
    /// tuwunel registers a separate user.
    case anotherUser
    /// Same user and device and the guest's token, nothing upgraded.
    case stillGuest
    /// A 4xx answer with this code before any stage.
    case refused(String)

    /// The command's spelling.
    var wire: String {
        switch self {
        case .inPlace: "in_place"
        case .anotherDevice: "another_device"
        case .anotherUser: "another_user"
        case .stillGuest: "still_guest"
        case .refused: "refused"
        }
    }
}

/// What becomes of the guest's token at an emulated upgrade.
package enum GuestOldToken: Sendable, Equatable {
    /// It stays valid as the full user's (tuwunel keeps old tokens, EI T8).
    case kept
    /// The answer carries a new token and the old one is answered 401 from then on.
    case revokedAtAnswer
    /// The old one is answered 401 from the moment the stage answer arrives, before the answer is written.
    case revokedBeforeAnswer

    /// The command's spelling.
    var wire: String {
        switch self {
        case .kept: "kept"
        case .revokedAtAnswer: "revoked_at_answer"
        case .revokedBeforeAnswer: "revoked_before_answer"
        }
    }
}

/// The proxy's guest state.
package struct ProxyGuestState: Sendable, Equatable {
    /// Requests refused by `guest_strict`.
    package let forbidden: Int
    /// The tokens it treats as guests'.
    package let guestTokens: [String]
    /// The tokens it answers 401.
    package let revokedTokens: [String]
}
