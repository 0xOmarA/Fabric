package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork
internal import FabricProtocol

/// `account.changePassword` (EI 1.34; `password_management.yaml`): `POST /account/password` behind
/// user-interactive authentication.
///
/// Other sessions are kept unless the user asks otherwise (`logout_devices` false by default, EI 3.1): secret
/// storage and backup do not depend on the password, so nothing else changes. The new password lives only in the
/// sealed intent payload until the request succeeds and the row is deleted; it is encoded by FabricAPI's request
/// model, so no file here reads its text. The new password is a `StrongPassword`, so the settings form (and any later
/// caller) judges the typed text with `PasswordStrength` and shows its shortfall before an operation can exist; a
/// server whose own policy refuses it ends the intent with `M_WEAK_PASSWORD`, which `PasswordChangeFailure` names.
///
/// ```swift
/// let operation = ChangePasswordOperation(newPassword: try StrongPassword(typed), otherSessions: .keep)
/// ```
package struct ChangePasswordOperation: AccountOperation {
    /// `account.changePassword`.
    package static let kindID = IntentKindID("account.changePassword")
    /// The server asks for the current password first.
    package static let authentication = OperationAuthentication.interactive

    /// The request without `auth`.
    private let request: ChangePasswordRequest

    /// Changes the password to `newPassword`, keeping or signing out the other sessions.
    package init(newPassword: StrongPassword, otherSessions: OtherSessions) {
        request = ChangePasswordRequest(newPassword: newPassword.passphrase, logoutDevices: otherSessions.logoutDevices)
    }

    /// What happens to the other sessions.
    package var otherSessions: OtherSessions {
        request.logoutDevices == true ? .signOut : .keep
    }

    /// `POST /account/password`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        let body = ChangePasswordRequest(newPassword: request.newPassword, logoutDevices: request.logoutDevices, auth: auth.data)
        _ = try await context.sender.send(ChangePassword(request: body), scope: context.scope, options: context.options(trace))
    }

    /// Decodes `{"request": {...}}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        request = try json.decode(ChangePasswordRequest.self, at: "request")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["request": request.jsonValue()]
    }
}

/// Why a password change failed for good, as the settings form tells the user: the server's weak-password refusal has
/// its own case, because the user can fix it by choosing another password, while every other end keeps the intent's
/// terminal reason.
package enum PasswordChangeFailure: Sendable, Equatable {
    /// `M_WEAK_PASSWORD`: the server's own policy refused the new password.
    case weakPassword
    /// Any other end, as the intent recorded it.
    case ended(TerminalReason)

    /// The failure a failed `account.changePassword` intent's terminal reason stands for.
    package init(_ reason: TerminalReason) {
        switch reason {
        case .rejected(let code) where MatrixErrorKind.payloadFree(code: code.rawValue) == .weakPassword: self = .weakPassword
        case .rejected, .gaveUp, .cancelled, .localFault, .concurrentEditing, .preconditionFailed: self = .ended(reason)
        }
    }
}

/// What a password change does to the user's other sessions.
package enum OtherSessions: Sendable, Equatable {
    /// They stay signed in (Fabric's default).
    case keep
    /// The server signs them out.
    case signOut

    /// The `logout_devices` member.
    var logoutDevices: Bool {
        switch self {
        case .keep: false
        case .signOut: true
        }
    }
}

/// `account.deactivate` (EI 1.34; `account_deactivation.yaml`): `POST /account/deactivate` behind
/// user-interactive authentication. Once it succeeded the device is gone on the server, so the settings flow that
/// submitted it enters the logout journal with the consent of the same confirmation (`AccountDeparture`).
///
/// ```swift
/// let outcome = await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet)
/// ```
package struct DeactivateAccountOperation: SessionEndingOperation {
    /// `account.deactivate`.
    package static let kindID = IntentKindID("account.deactivate")
    /// The server asks for the password (or `m.oauth` approval) first.
    package static let authentication = OperationAuthentication.interactive

    /// Whether the server is asked to erase the user's content.
    package let erasure: ContentErasure

    /// Deactivates the account with `erasure`.
    package init(erasure: ContentErasure) {
        self.erasure = erasure
    }

    /// `POST /account/deactivate`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        let body = DeactivateAccountRequest(auth: auth.data, erase: erasure.erase)
        _ = try await context.sender.send(DeactivateAccount(request: body), scope: context.scope, options: context.options(trace))
    }

    /// Decodes `{"erasure": "keepContent" | "eraseContent"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "erasure") {
        case "keepContent": erasure = .keepContent
        case "eraseContent": erasure = .eraseContent
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.deactivate.erasure")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch erasure {
        case .keepContent: ["erasure": "keepContent"]
        case .eraseContent: ["erasure": "eraseContent"]
        }
    }
}

/// `account.logoutAll` (EI 3.1 `logout_all`; `logout.yaml`): `POST /logout/all` ends every session of the user,
/// this device's included, offered in account settings as "Sign out everywhere" with the consent of its
/// confirmation. The access token alone authenticates it. Once it succeeded this device's token is dead, so the
/// settings flow enters the logout journal with the same consent (`AccountDeparture`), whose server logout then
/// finds the token already ended (a 401 completes the step).
///
/// ```swift
/// let outcome = await departure.depart(LogoutAllOperation(), consent: consent, responder: sheet)
/// ```
package struct LogoutAllOperation: SessionEndingOperation {
    /// `account.logoutAll`.
    package static let kindID = IntentKindID("account.logoutAll")
    /// The access token authenticates it; no stage is asked.
    package static let authentication = OperationAuthentication.accessToken

    /// Signs out every session of the account's user.
    package init() {}

    /// `POST /logout/all`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        _ = try await context.sender.send(LogoutAll(), scope: context.scope, options: context.options(trace))
    }

    /// Decodes `{}`: the operation has no parameters.
    package init(json: JSONView) throws(JSONDecodingError) {
        _ = try json.members()
    }

    /// Encodes `{}`.
    package func jsonValue() -> JSONValue {
        .object(JSONObject(members: []))
    }
}

/// Whether a deactivation asks the server to erase the user's content.
package enum ContentErasure: Sendable, Equatable {
    /// Content stays (`erase` false).
    case keepContent
    /// The server erases what it can (`erase` true).
    case eraseContent

    /// The `erase` member.
    var erase: Bool {
        switch self {
        case .keepContent: false
        case .eraseContent: true
        }
    }
}

/// `account.administrativeContact` (EI 1.34; `administrative_contact.yaml`): adds a validated email address or
/// phone number to the account (`POST /account/3pid/add`, behind user-interactive authentication) or removes one
/// (`POST /account/3pid/delete`), and binds one to an identity server (`POST /account/3pid/bind`) or unbinds it
/// (`POST /account/3pid/unbind`). The validation itself (`ValidationTokens`: the link the user follows, or the
/// texted or mailed code Fabric submits to the answer's `submit_url`) happens in the settings sheet before the
/// operation is submitted, so an add carries only a validated contact; the deprecated `POST /account/3pid` is never
/// sent.
/// Binding and unbinding are not served by every homeserver (tuwunel answers `M_UNRECOGNIZED`); the refusal ends
/// the intent with the server's code, which the sheet shows.
///
/// ```swift
/// let validation = try await ValidationTokens(sender: coordinator).contactEmail(address, at: homeserver, trace: .random())
/// // the user followed the link:
/// let operation = AdministrativeContactOperation.add(ValidatedContact(validation))
/// ```
package enum AdministrativeContactOperation: AccountOperation {
    /// `account.administrativeContact`.
    package static let kindID = IntentKindID("account.administrativeContact")
    /// Adding asks for the password first.
    package static let authentication = OperationAuthentication.interactive
    /// Removing a contact the server does not have is done.
    package static let notFoundMeaning = RejectionMeaning.alreadyDone

    /// Adds the contact the user validated.
    case add(ValidatedContact)
    /// Removes a contact.
    case remove(medium: Delete3pidFromAccountRequestMedium, address: String)
    /// Binds a contact the user validated through an identity server to that server, so others find the account
    /// by it.
    case bind(IdentityServerBinding)
    /// Unbinds a contact from the identity server it was bound to, or from the one the homeserver remembers.
    case unbind(medium: Unbind3pidFromAccountRequestMedium, address: String, identityServer: IdentityServerChoice)

    /// `POST /account/3pid/add`, `/delete`, `/bind` or `/unbind`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        switch self {
        case .add(let contact):
            let body = Add3PIDRequest(auth: auth.data, clientSecret: contact.clientSecret, sid: contact.sid)
            _ = try await context.sender.send(Add3PID(request: body), scope: context.scope, options: context.options(trace))
        case .remove(let medium, let address):
            let body = Delete3pidFromAccountRequest(medium: medium, address: address)
            _ = try await context.sender.send(Delete3pidFromAccount(request: body), scope: context.scope, options: context.options(trace))
        case .bind(let binding):
            let body = Bind3PIDRequest(
                clientSecret: binding.contact.clientSecret, idServer: binding.identityServer, idAccessToken: binding.identityServerToken,
                sid: binding.contact.sid)
            _ = try await context.sender.send(Bind3PID(request: body), scope: context.scope, options: context.options(trace))
        case .unbind(let medium, let address, let identityServer):
            let body = Unbind3pidFromAccountRequest(idServer: identityServer.idServer, medium: medium, address: address)
            _ = try await context.sender.send(Unbind3pidFromAccount(request: body), scope: context.scope, options: context.options(trace))
        }
    }

    /// Decodes `{"action": "add", "sid": s, "clientSecret": c}`, `{"action": "remove", "medium": m, "address": a}`,
    /// `{"action": "bind", "sid": s, "clientSecret": c, "idServer": i, "idAccessToken": t}` or
    /// `{"action": "unbind", "medium": m, "address": a, "idServer": i?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "action") {
        case "add":
            self = .add(
                ValidatedContact(sid: try json.decode(String.self, at: "sid"), clientSecret: try json.decode(String.self, at: "clientSecret")))
        case "remove":
            self = .remove(
                medium: try json.decode(Delete3pidFromAccountRequestMedium.self, at: "medium"),
                address: try json.decode(String.self, at: "address"))
        case "bind":
            self = .bind(
                IdentityServerBinding(
                    contact: ValidatedContact(
                        sid: try json.decode(String.self, at: "sid"), clientSecret: try json.decode(String.self, at: "clientSecret")),
                    identityServer: try json.decode(String.self, at: "idServer"),
                    identityServerToken: try json.decode(String.self, at: "idAccessToken")))
        case "unbind":
            let identityServer: IdentityServerChoice =
                switch try json.decodeOptional(String.self, at: "idServer") {
                case .some(let server): .named(server)
                case .none: .remembered
                }
            self = .unbind(
                medium: try json.decode(Unbind3pidFromAccountRequestMedium.self, at: "medium"),
                address: try json.decode(String.self, at: "address"), identityServer: identityServer)
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.administrativeContact.action")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .add(let contact):
            return ["action": "add", "sid": .string(contact.sid), "clientSecret": .string(contact.clientSecret)]
        case .remove(let medium, let address):
            return ["action": "remove", "medium": medium.jsonValue(), "address": .string(address)]
        case .bind(let binding):
            return [
                "action": "bind", "sid": .string(binding.contact.sid), "clientSecret": .string(binding.contact.clientSecret),
                "idServer": .string(binding.identityServer), "idAccessToken": .string(binding.identityServerToken),
            ]
        case .unbind(let medium, let address, let identityServer):
            var members: [JSONObject.Member] = [
                JSONObject.Member(key: "action", value: "unbind"), JSONObject.Member(key: "medium", value: medium.jsonValue()),
                JSONObject.Member(key: "address", value: .string(address)),
            ]
            if case .named(let server) = identityServer {
                members.append(JSONObject.Member(key: "idServer", value: .string(server)))
            }
            return .object(JSONObject(members: members))
        }
    }
}

/// A contact validated through an identity server, and the server to bind it to.
package struct IdentityServerBinding: Sendable, Equatable {
    /// The identity server's validation session.
    package let contact: ValidatedContact
    /// The identity server's host name (`id_server`), without scheme.
    package let identityServer: String
    /// The access token Fabric holds for that identity server (`id_access_token`).
    package let identityServerToken: String

    /// A binding of `contact` to `identityServer`, authorised by `identityServerToken`.
    package init(contact: ValidatedContact, identityServer: String, identityServerToken: String) {
        self.contact = contact
        self.identityServer = identityServer
        self.identityServerToken = identityServerToken
    }
}

/// Which identity server an unbind addresses.
package enum IdentityServerChoice: Sendable, Equatable {
    /// The one the homeserver remembers the contact was bound through (`id_server` absent).
    case remembered
    /// This one (`id_server`).
    case named(String)

    /// The `id_server` member.
    var idServer: String? {
        switch self {
        case .remembered: nil
        case .named(let server): server
        }
    }
}

/// A third-party identifier the user validated through the homeserver's `requestToken` session.
package struct ValidatedContact: Sendable, Equatable {
    /// The validation session ID.
    package let sid: String
    /// The client secret sent with the token request.
    package let clientSecret: String

    /// A validated contact of the session `sid`.
    package init(sid: String, clientSecret: String) {
        self.sid = sid
        self.clientSecret = clientSecret
    }

    /// The contact of `validation`, once it is validated: the user followed the link of a session without a
    /// `submit_url`, or `ValidationTokens.submit(token:for:hosts:trace:)` answered `.validated`. The submit URL is
    /// not kept: an add presents only the session and its secret.
    package init(_ validation: ThreePidValidation) {
        self.init(sid: validation.sid, clientSecret: validation.clientSecret)
    }
}
