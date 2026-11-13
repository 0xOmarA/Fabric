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

    /// On a legacy server `m.change_password` must not be disabled; an OAuth server changes it on its account page.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        OperationPermission(policy.passwordChange)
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
        case .rejected, .gaveUp, .cancelled, .localFault, .concurrentEditing, .preconditionFailed, .notPermittedByServer, .notConfirmed:
            self = .ended(reason)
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
/// `erase` is sent only when the user asked for it, and only to a server that advertises v1.10 or later, which added it
/// (`deactivationErasure`): asking an older server is withheld before anything is sent. `id_server` names the account's
/// identity server when the settings know one, otherwise the homeserver unbinds each address from the server it was
/// bound with. The answer's `id_server_unbind_result` is handed to the run as the intent's receipt
/// (`OperationReceipts`), so the settings can say when an address may still be linked on an identity server. On a
/// server that uses the OAuth 2.0 API the request is never sent: the client MUST refer the user to the account page
/// instead (`AccountManagementPolicy.deactivation`); OAuth's `m.oauth` stage belongs only to the cross-signing reset.
///
/// ```swift
/// let outcome = await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet)
/// ```
package struct DeactivateAccountOperation: SessionEndingOperation {
    /// `account.deactivate`.
    package static let kindID = IntentKindID("account.deactivate")
    /// The server asks for the password first.
    package static let authentication = OperationAuthentication.interactive

    /// Whether the server is asked to erase the user's content.
    package let erasure: ContentErasure
    /// Which identity server the homeserver unbinds the account's addresses from.
    package let identityServer: UnbindTarget

    /// Deactivates the account with `erasure`, unbinding the addresses from the identity servers they were bound with.
    package init(erasure: ContentErasure) {
        self.init(erasure: erasure, identityServer: .remembered)
    }

    /// Deactivates the account with `erasure`, unbinding the addresses from `identityServer`.
    package init(erasure: ContentErasure, identityServer: UnbindTarget) {
        self.erasure = erasure
        self.identityServer = identityServer
    }

    /// Native on a legacy server; an OAuth server deactivates on its account page. Erasing needs a server that takes
    /// `erase` (v1.10).
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        let route = OperationPermission(policy.deactivation)
        guard case .permitted = route, case .eraseContent = erasure else {
            return route
        }
        switch policy.deactivationErasure {
        case .offered: return .permitted
        case .notOffered(let refusal): return .withheld(refusal)
        case .unknown: return .undetermined
        }
    }

    /// `POST /account/deactivate`, keeping the answer's unbind result as the intent's receipt.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        let body = DeactivateAccountRequest(auth: auth.data, idServer: identityServer.idServer, erase: erasure.erase)
        let answer = try await context.sender.send(DeactivateAccount(request: body), scope: context.scope, options: context.options(trace))
        if let result = IdentityServerUnbindResult(answer.value.idServerUnbindResult.wireValue) {
            context.receipts.record(.identityServerUnbind(result), for: trace)
        }
    }

    /// Decodes `{"erasure": "keepContent" | "eraseContent", "idServer": i?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "erasure") {
        case "keepContent": erasure = .keepContent
        case "eraseContent": erasure = .eraseContent
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.deactivate.erasure")))
        }
        identityServer =
            switch try json.decodeOptional(String.self, at: "idServer") {
            case .some(let server): .named(server)
            case .none: .remembered
            }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var members = [JSONObject.Member(key: "erasure", value: .string(erasure.wireName))]
        if case .named(let server) = identityServer {
            members.append(JSONObject.Member(key: "idServer", value: .string(server)))
        }
        return .object(JSONObject(members: members))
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

    /// Native on a legacy server; an OAuth server lists the sessions on its account page.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        OperationPermission(policy.signOutEverywhere)
    }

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
    /// Content stays: no `erase` is sent, which the server reads as false (and a server before v1.10 never knew).
    case keepContent
    /// The server erases what it can (`erase` true, v1.10).
    case eraseContent

    /// The `erase` member: sent only to ask for erasure.
    var erase: Bool? {
        switch self {
        case .keepContent: nil
        case .eraseContent: true
        }
    }

    /// The name the intent's payload stores.
    var wireName: String {
        switch self {
        case .keepContent: "keepContent"
        case .eraseContent: "eraseContent"
        }
    }
}

/// `account.administrativeContact` (EI 1.34; `administrative_contact.yaml`): adds a validated email address or
/// phone number to the account (`POST /account/3pid/add`, behind user-interactive authentication) or removes one
/// (`POST /account/3pid/delete`), and binds one at the account's identity server (`POST /account/3pid/bind`) or
/// unbinds it (`POST /account/3pid/unbind`). The validation itself (`ValidationTokens` for the homeserver,
/// `IdentityValidation` for the identity server) happens in the settings sheet before the operation is submitted:
/// the user follows the link, or Fabric submits the texted or mailed code to the token answer's `submit_url`
/// (`ValidationTokens.submit`), so an add carries only a validated contact; the deprecated `POST /account/3pid` is
/// never sent.
///
/// A bind names the identity server whose validation session it presents, and nothing else: the `id_server` and the
/// `id_access_token` come from the account's identity session when the request is made (EI 1.37), so no identity
/// token is ever written into the intent. A bind prepared for another identity server than the account uses by then,
/// or made while the session refuses (no server chosen, none wanted, terms to accept), sends nothing and ends with the
/// refusal's code (`IdentityRefusal`). Binding and unbinding are not served by every homeserver (tuwunel answers
/// `M_UNRECOGNIZED`); the refusal ends the intent with the server's code, which the sheet shows.
///
/// ```swift
/// let session = try await IdentityValidation(identity: session).requestEmail(address, interaction: .user(sheet), trace: .random())
/// // the user follows the link, then:
/// let operation = AdministrativeContactOperation.bind(IdentityServerBinding(contact: session.contact, server: session.server))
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
    /// Removes a contact, unbinding it from `identityServer` (the one it was bound with when the homeserver remembers it).
    case remove(medium: Delete3pidFromAccountRequestMedium, address: String, identityServer: UnbindTarget = .remembered)
    /// Binds a contact the user validated at an identity server to that server, so others find the account by it.
    case bind(IdentityServerBinding)
    /// Unbinds a contact from the identity server it names, or from the one the homeserver remembers.
    case unbind(medium: Unbind3pidFromAccountRequestMedium, address: String, identityServer: UnbindTarget)

    /// Adding and removing need `contactChanges` (`m.3pid_changes`, absent means allowed; an OAuth server's account
    /// page); binding and unbinding at an identity server change no contact of the account and are always sent.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        switch self {
        case .add, .remove: OperationPermission(policy.contactChanges)
        case .bind, .unbind: .permitted
        }
    }

    /// `POST /account/3pid/add`, `/delete` or `/unbind`; a bind goes through `attempt`, which needs the identity session.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        switch self {
        case .add(let contact):
            let body = Add3PIDRequest(auth: auth.data, clientSecret: contact.clientSecret, sid: contact.sid)
            _ = try await context.sender.send(Add3PID(request: body), scope: context.scope, options: context.options(trace))
        case .remove(let medium, let address, let identityServer):
            let body = Delete3pidFromAccountRequest(idServer: identityServer.idServer, medium: medium, address: address)
            let answer = try await context.sender.send(Delete3pidFromAccount(request: body), scope: context.scope, options: context.options(trace))
            if let result = IdentityServerUnbindResult(answer.value.idServerUnbindResult.wireValue) {
                context.receipts.record(.identityServerUnbind(result), for: trace)
            }
        case .bind:
            throw .localFault(.unclassifiedTransportOutcome)
        case .unbind(let medium, let address, let identityServer):
            let body = Unbind3pidFromAccountRequest(idServer: identityServer.idServer, medium: medium, address: address)
            _ = try await context.sender.send(Unbind3pidFromAccount(request: body), scope: context.scope, options: context.options(trace))
        }
    }

    /// A bind takes the identity server and its token from the account's identity session, with nobody at hand to ask
    /// for terms; every other action is its request.
    package func attempt(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(OperationAttemptFailure) {
        guard case .bind(let binding) = self else {
            do {
                try await send(auth: auth, in: context, trace: trace)
            } catch {
                throw .network(error)
            }
            return
        }
        let credentials = try await Self.credentials(for: binding, in: context, trace: trace)
        let body = Bind3PIDRequest(
            clientSecret: binding.contact.clientSecret, idServer: credentials.idServer, idAccessToken: credentials.token, sid: binding.contact.sid)
        do {
            _ = try await context.sender.send(Bind3PID(request: body), scope: context.scope, options: context.options(trace))
        } catch {
            throw .network(error)
        }
    }

    /// The identity session's server and token, which must be the server `binding` was validated at.
    private static func credentials(for binding: IdentityServerBinding, in context: OperationContext, trace: TraceID)
        async throws(OperationAttemptFailure) -> IdentityServerCredentials
    {
        guard case .session(let identity) = context.identity else {
            throw try refusal(IdentityRefusal.identityServerNotChosen)
        }
        let credentials: IdentityServerCredentials
        do {
            credentials = try await identity.credentials(interaction: .none, trace: trace)
        } catch {
            switch error {
            case .network(let failure): throw .network(failure)
            case .storeUnavailable: throw .storage
            case .notYetKnown, .unanswered, .disabled, .misconfigured, .termsRequired, .termsDeclined, .notRegistered:
                throw try refusal(error.refusalCode ?? IdentityRefusal.identityServerNotChosen)
            }
        }
        guard credentials.server == binding.server else {
            throw try refusal(IdentityRefusal.identityServerChanged)
        }
        return credentials
    }

    /// The refusal of `code`.
    private static func refusal(_ code: String) throws(OperationAttemptFailure) -> OperationAttemptFailure {
        guard let errorCode = try? ErrorCode(code) else {
            throw .network(.localFault(.unclassifiedTransportOutcome))
        }
        return .refused(errorCode)
    }

    /// Decodes `{"action": "add", "sid": s, "clientSecret": c}`,
    /// `{"action": "remove", "medium": m, "address": a, "idServer": i?}`,
    /// `{"action": "bind", "sid": s, "clientSecret": c, "idServer": url}` or
    /// `{"action": "unbind", "medium": m, "address": a, "idServer": i?}`. A bind of an earlier build named the server by
    /// its host (`id.example.org`), read as `https://` that host; the token it carried is never read.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "action") {
        case "add":
            self = .add(
                ValidatedContact(sid: try json.decode(String.self, at: "sid"), clientSecret: try json.decode(String.self, at: "clientSecret")))
        case "remove":
            let identityServer: UnbindTarget =
                switch try json.decodeOptional(String.self, at: "idServer") {
                case .some(let server): .named(server)
                case .none: .remembered
                }
            self = .remove(
                medium: try json.decode(Delete3pidFromAccountRequestMedium.self, at: "medium"),
                address: try json.decode(String.self, at: "address"), identityServer: identityServer)
        case "bind":
            let text = try json.decode(String.self, at: "idServer")
            guard let server = try? IdentityServerURL(validating: text.contains("://") ? text : "https://" + text) else {
                throw JSONDecodingError(path: [.key("idServer")], failure: .constraint(JSONConstraintViolation(rule: "account.administrativeContact.idServer")))
            }
            self = .bind(
                IdentityServerBinding(
                    contact: ValidatedContact(sid: try json.decode(String.self, at: "sid"), clientSecret: try json.decode(String.self, at: "clientSecret")),
                    server: server))
        case "unbind":
            let identityServer: UnbindTarget =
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
        case .remove(let medium, let address, let identityServer):
            var members: [JSONObject.Member] = [
                JSONObject.Member(key: "action", value: "remove"), JSONObject.Member(key: "medium", value: medium.jsonValue()),
                JSONObject.Member(key: "address", value: .string(address)),
            ]
            if case .named(let server) = identityServer {
                members.append(JSONObject.Member(key: "idServer", value: .string(server)))
            }
            return .object(JSONObject(members: members))
        case .bind(let binding):
            return [
                "action": "bind", "sid": .string(binding.contact.sid), "clientSecret": .string(binding.contact.clientSecret),
                "idServer": binding.server.jsonValue(),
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

/// A contact validated at an identity server, to bind there.
package struct IdentityServerBinding: Sendable, Equatable {
    /// The identity server's validation session.
    package let contact: ValidatedContact
    /// The identity server the session belongs to.
    package let server: IdentityServerURL

    /// A binding of `contact` at `server`.
    package init(contact: ValidatedContact, server: IdentityServerURL) {
        self.contact = contact
        self.server = server
    }
}

/// Which identity server an unbind addresses.
package enum UnbindTarget: Sendable, Equatable {
    /// The one the homeserver remembers the contact was bound through (`id_server` absent).
    case remembered
    /// This one (`id_server`, its host and port).
    case named(String)

    /// The `id_server` member.
    var idServer: String? {
        switch self {
        case .remembered: nil
        case .named(let server): server
        }
    }
}

/// A third-party identifier the user validated through a `requestToken` session: the homeserver's for an add, the
/// identity server's for a bind.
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
