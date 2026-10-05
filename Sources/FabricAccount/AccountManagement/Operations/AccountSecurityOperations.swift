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
/// model, so no file here reads its text.
///
/// ```swift
/// let operation = ChangePasswordOperation(newPassword: Passphrase(typed), otherSessions: .keep)
/// ```
package struct ChangePasswordOperation: AccountOperation {
    /// `account.changePassword`.
    package static let kindID = IntentKindID("account.changePassword")
    /// The server asks for the current password first.
    package static let authentication = OperationAuthentication.interactive

    /// The request without `auth`.
    private let request: ChangePasswordRequest

    /// Changes the password to `newPassword`, keeping or signing out the other sessions.
    package init(newPassword: Passphrase, otherSessions: OtherSessions) {
        request = ChangePasswordRequest(newPassword: newPassword, logoutDevices: otherSessions.logoutDevices)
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
/// submitted it enters the logout journal with the consent of the same confirmation.
///
/// ```swift
/// let operation = DeactivateAccountOperation(erasure: .keepContent)
/// ```
package struct DeactivateAccountOperation: AccountOperation {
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
/// (`POST /account/3pid/delete`). The validation itself (`requestToken`, the link the user follows) happens in
/// the settings sheet before the operation is submitted; the deprecated `POST /account/3pid` is never sent.
///
/// ```swift
/// let operation = AdministrativeContactOperation.add(ValidatedContact(sid: sid, clientSecret: secret))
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

    /// `POST /account/3pid/add` or `POST /account/3pid/delete`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        switch self {
        case .add(let contact):
            let body = Add3PIDRequest(auth: auth.data, clientSecret: contact.clientSecret, sid: contact.sid)
            _ = try await context.sender.send(Add3PID(request: body), scope: context.scope, options: context.options(trace))
        case .remove(let medium, let address):
            let body = Delete3pidFromAccountRequest(medium: medium, address: address)
            _ = try await context.sender.send(Delete3pidFromAccount(request: body), scope: context.scope, options: context.options(trace))
        }
    }

    /// Decodes `{"action": "add", "sid": s, "clientSecret": c}` or `{"action": "remove", "medium": m, "address": a}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "action") {
        case "add":
            self = .add(
                ValidatedContact(sid: try json.decode(String.self, at: "sid"), clientSecret: try json.decode(String.self, at: "clientSecret")))
        case "remove":
            self = .remove(
                medium: try json.decode(Delete3pidFromAccountRequestMedium.self, at: "medium"),
                address: try json.decode(String.self, at: "address"))
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.administrativeContact.action")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .add(let contact):
            ["action": "add", "sid": .string(contact.sid), "clientSecret": .string(contact.clientSecret)]
        case .remove(let medium, let address):
            ["action": "remove", "medium": medium.jsonValue(), "address": .string(address)]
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
}
