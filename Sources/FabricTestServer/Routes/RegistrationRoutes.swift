import FabricCore
import FabricJSON

/// How the model answers a guest upgrade: `POST /register` (kind `user`) carrying `guest_access_token`.
///
/// `asTuwunel` is tuwunel 1.9.3 (EI T7): the token is ignored, so a `username` that is taken (the guest's own) is
/// refused 400 `M_USER_IN_USE` before any stage, and another one registers a separate user through the normal stages
/// while the guest stays a guest. The other cases emulate a server that upgrades, ported from the fault proxy's
/// `guest_rules.py`: a challenge with one `m.login.registration_token` stage, then the upgrade the case names.
package enum GuestUpgrade: Sendable, Equatable {
    /// tuwunel's behaviour.
    case asTuwunel
    /// The guest's user becomes a full user on the same device; `OldGuestToken` says what the answer's token is.
    case inPlace(OldGuestToken)
    /// The guest's user becomes a full user and the answer names a new device; the old token is kept or revoked.
    case anotherDevice(OldGuestToken)
    /// The request registers a separate user (`<username>-other-<n>`) through the normal stages.
    case anotherUser
    /// The answer names the guest's user, device and token, and nothing changed.
    case stillGuest
    /// Refused before any stage with `errcode`: 400 for `M_USER_IN_USE`, else 403.
    case refused(errcode: String)
}

/// What becomes of a guest's token when an emulated upgrade succeeds.
package enum OldGuestToken: Sendable, Hashable {
    /// It keeps working and the answer carries it (tuwunel keeps old tokens, EI T8).
    case kept
    /// As `kept`, but the answer is held until the test calls `ServerModel.releaseHeldUpgrade()` or answers the parked
    /// request itself: the server performed the upgrade and the client has not heard, so a test can lose the answer of
    /// an upgrade whose old token goes on working.
    case keptAnswerHeld
    /// The answer carries a new token for the device and the old one is answered 401 `M_UNKNOWN_TOKEN` from then on.
    case revokedAtAnswer
    /// As `revokedAtAnswer`, but the old token is refused from the moment the stage answer arrives and the answer is
    /// held until the test calls `ServerModel.releaseHeldUpgrade()`, so the client's own requests meet the rejection
    /// first.
    case revokedBeforeAnswer
}

extension OldGuestToken {
    /// Whether the old token stops working at the upgrade.
    var revokes: Bool {
        switch self {
        case .kept, .keptAnswerHeld: false
        case .revokedAtAnswer, .revokedBeforeAnswer: true
        }
    }

    /// Whether the upgrade's answer is held until the test delivers or loses it.
    var holdsAnswer: Bool {
        switch self {
        case .kept, .revokedAtAnswer: false
        case .keptAnswerHeld, .revokedBeforeAnswer: true
        }
    }
}

/// What the model decided for one registration request.
enum RegistrationDecision {
    /// Answer now.
    case answer(ServerResponse)
    /// Park the request: its answer is held.
    case hold
}

/// Registration, guest registration, the guest upgrade and `whoami`.
extension ModelState {
    /// `POST /register`.
    mutating func register(_ request: ModelRequest) throws(ModelRefusal) -> RegistrationDecision {
        if request.query("kind") == "guest" {
            return .answer(try registerGuest())
        }
        let body = try request.requireJSON()
        if let guestToken = body.field("guest_access_token")?.textValue {
            switch upgrade {
            case .asTuwunel:
                break
            case .anotherUser:
                let username = body.field("username")?.textValue ?? "guest"
                let other = body.setting("username", to: .string("\(username)-other-\(newGuestLocalpart())"))
                return .answer(try registerUser(other, request: request))
            case .refused(let errcode):
                return .answer(
                    .matrixError(status: errcode == "M_USER_IN_USE" ? 400 : 403, errcode: errcode, message: "refused"))
            case .inPlace(let old), .anotherDevice(let old):
                return try emulateUpgrade(body, request: request, guestToken: guestToken, old: old)
            case .stillGuest:
                return try emulateUpgrade(body, request: request, guestToken: guestToken, old: .kept)
            }
        }
        return .answer(try registerUser(body, request: request))
    }

    /// `GET /account/whoami`.
    func whoami(_ device: DeviceRef) -> ServerResponse {
        var members = [ModelMember("user_id", .string(device.user)), ModelMember("device_id", .string(device.device))]
        if users[device.user]?.kind == .guest {
            members.append(ModelMember("is_guest", true))
        }
        return .ok(.members(members))
    }

    /// `POST /register?kind=guest`.
    private mutating func registerGuest() throws(ModelRefusal) -> ServerResponse {
        guard guestRegistration == .allowed else {
            throw .guestAccessForbidden
        }
        let device = try register(localpart: newGuestLocalpart(), kind: .guest, deviceId: nil)
        return registrationAnswer(device)
    }

    /// A normal registration: a taken `username` is refused before any stage, then the registration-token stage, then
    /// the user with a first device (`device_id` when the body names one).
    private mutating func registerUser(_ body: JSONValue, request: ModelRequest) throws(ModelRefusal) -> ServerResponse
    {
        let username = body.field("username")?.textValue
        if let username, users["@\(username):\(serverName)"] != nil {
            throw .userInUse
        }
        if let challenge = try stage(body) {
            return challenge
        }
        let localpart = username ?? "user\(newGuestLocalpart())"
        let device = try register(localpart: localpart, kind: .full, deviceId: body.field("device_id")?.textValue)
        return registrationAnswer(device)
    }

    /// The emulated upgrade of the guest whose token is `guestToken`, once its stage is complete.
    private mutating func emulateUpgrade(_ body: JSONValue, request: ModelRequest, guestToken: String, old: OldGuestToken)
        throws(ModelRefusal) -> RegistrationDecision
    {
        if let challenge = try stage(body) {
            return .answer(challenge)
        }
        guard let guest = devices.first(where: { $0.token.text == guestToken }) else {
            throw .unknownToken
        }
        let device = DeviceRef(user: guest.user, device: guest.device)
        if case .stillGuest = upgrade {
            return .answer(registrationAnswer(device))
        }
        users[guest.user]?.kind = .full
        let answered: DeviceRef
        switch upgrade {
        case .anotherDevice:
            answered = addDevice(user: guest.user, deviceId: nil)
            if old.revokes {
                revokedTokens.insert(guestToken)
                if let index = deviceIndex(device) {
                    devices[index].token = newTokenText()
                }
            }
        case .inPlace, .asTuwunel, .anotherUser, .stillGuest, .refused:
            answered = device
            if old.revokes {
                _ = rotateToken(of: device)
            }
        }
        let answer = registrationAnswer(answered)
        guard old.holdsAnswer else {
            return .answer(answer)
        }
        heldUpgrade = HeldAnswer(request: request.request, response: answer)
        return .hold
    }

    /// The registration-token stage of `body`: `nil` once it is complete (its session is then closed), else the answer
    /// that asks for it again. A stage for a session the model never opened is refused 403.
    private mutating func stage(_ body: JSONValue) throws(ModelRefusal) -> ServerResponse? {
        let flows: JSONValue = [["stages": ["m.login.registration_token"]]]
        guard let auth = body.field("auth"), auth.field("type")?.textValue == "m.login.registration_token" else {
            return .json(
                status: 401, .members([ModelMember("flows", flows), ModelMember("session", .string(newSession()))]))
        }
        guard let session = auth.field("session")?.textValue, uiaSessions.contains(session) else {
            throw .forbidden("M_FORBIDDEN: UIAA session does not exist.")
        }
        guard auth.field("token")?.textValue == registrationToken else {
            return .json(
                status: 401,
                .members([
                    ModelMember("flows", flows), ModelMember("session", .string(session)),
                    ModelMember("errcode", "M_FORBIDDEN"), ModelMember("error", "Invalid registration token."),
                ]))
        }
        uiaSessions.remove(session)
        return nil
    }
}
