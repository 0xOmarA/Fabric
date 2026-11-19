package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork

/// `edge.profileEdit` (ES 3.x, backbone 4.7; `profile.yaml`): sets or removes one field of the user's own
/// profile (`displayname`, `avatar_url`, `m.tz` or a namespaced custom field) with
/// `PUT`/`DELETE /profile/{userId}/{keyName}`.
///
/// Edits run in the account-security lane, so two quick edits of the same field reach the server in the order
/// the user made them; a request is a value write, so a resend after a lost response is harmless. A field the server
/// manages (`m.profile_fields`, or the deprecated `m.set_displayname` and `m.set_avatar_url`) is never sent, and a
/// removal needs a server that advertises v1.16 (`AccountManagementPolicy.profileField(_:)`).
///
/// ```swift
/// let operation = ProfileEditOperation.set(field: "displayname", value: .string("Alice"))
/// ```
package enum ProfileEditOperation: AccountOperation {
    /// `edge.profileEdit`.
    package static let kindID = IntentKindID("edge.profileEdit")
    /// The access token alone authenticates profile edits.
    package static let authentication = OperationAuthentication.accessToken
    /// Removing a field the profile does not have is done.
    package static let notFoundMeaning = RejectionMeaning.alreadyDone
    /// The profile's own lane: a profile edit waits only for earlier profile edits, never for an identity operation
    /// that waits for the person or that the server keeps refusing (K11, 2026-11-18).
    package static let lane = LaneKey.profile

    /// Sets `field` to `value`.
    case set(field: String, value: JSONValue)
    /// Removes `field`.
    case remove(field: String)

    /// The field must be editable; a removal must also be offered.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        switch self {
        case .set(let field, _):
            switch policy.profileField(field) {
            case .editable: .permitted
            case .managedByServer(let refusal): .withheld(refusal)
            case .unknown: .undetermined
            }
        case .remove(let field):
            switch policy.profileField(field) {
            case .editable(.offered): .permitted
            case .editable(.notOffered): .withheld(.specVersion(AccountManagementPolicy.profileFieldsVersion))
            case .managedByServer(let refusal): .withheld(refusal)
            case .unknown: .undetermined
            }
        }
    }

    /// `PUT` or `DELETE /profile/{userId}/{keyName}` for the account's own user.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        switch self {
        case .set(let field, let value):
            let content = JSONObject(members: [JSONObject.Member(key: JSONKey(field), value: value)])
            _ = try await context.sender.send(
                SetProfileField(userId: context.user, keyName: field, content: content), scope: context.scope,
                options: context.options(trace))
        case .remove(let field):
            _ = try await context.sender.send(
                DeleteProfileField(userId: context.user, keyName: field), scope: context.scope, options: context.options(trace))
        }
    }

    /// Decodes `{"action": "set", "field": f, "value": v}` or `{"action": "remove", "field": f}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let field = try json.decode(String.self, at: "field")
        switch try json.decode(String.self, at: "action") {
        case "set": self = .set(field: field, value: try json.member("value").value())
        case "remove": self = .remove(field: field)
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.profileEdit.action")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let field, let value): ["action": "set", "field": .string(field), "value": value]
        case .remove(let field): ["action": "remove", "field": .string(field)]
        }
    }
}

/// `edge.adminModeration` (ES 3.x, backbone 4.7; `admin.yaml`): a server administrator locks or unlocks, suspends
/// or unsuspends another user (`PUT /admin/lock/{userId}`, `PUT /admin/suspend/{userId}`), sent only when the
/// server's `m.account_moderation` capability grants that action (`lock` or `suspend`; absent means not granted,
/// `AccountManagementPolicy.moderation(_:)`), which `AccountOperationKind` checks before every attempt. Each request
/// sets a value, so a resend is harmless.
///
/// ```swift
/// let operation = AdminModerationOperation(user: spammer, action: .lock(.on))
/// ```
package struct AdminModerationOperation: AccountOperation {
    /// `edge.adminModeration`.
    package static let kindID = IntentKindID("edge.adminModeration")
    /// The administrator's access token authenticates it.
    package static let authentication = OperationAuthentication.accessToken
    /// The administration's own lane: a lock or a suspension never waits behind this account's own identity operation,
    /// password change or device removal in `.serial(.accountSecurity)`.
    package static let lane = LaneKey.administration

    /// The user moderated.
    package let user: UserId
    /// What is set.
    package let action: ModerationAction

    /// Applies `action` to `user`.
    package init(user: UserId, action: ModerationAction) {
        self.user = user
        self.action = action
    }

    /// `m.account_moderation` must grant the action, for applying and lifting alike.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        switch action {
        case .lock: OperationPermission(policy.moderation(.lock))
        case .suspend: OperationPermission(policy.moderation(.suspend))
        }
    }

    /// `PUT /admin/lock/{userId}` or `PUT /admin/suspend/{userId}`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        switch action {
        case .lock(let switching):
            _ = try await context.sender.send(
                SetAdminLockUser(userId: user, request: SetAdminLockUserRequest(locked: switching.applied)), scope: context.scope,
                options: context.options(trace))
        case .suspend(let switching):
            _ = try await context.sender.send(
                SetAdminSuspendUser(userId: user, request: SetAdminSuspendUserRequest(suspended: switching.applied)),
                scope: context.scope, options: context.options(trace))
        }
    }

    /// Decodes `{"user": id, "action": "lock" | "suspend", "switch": "on" | "off"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        let switching: ModerationSwitch
        switch try json.decode(String.self, at: "switch") {
        case "on": switching = .on
        case "off": switching = .off
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.adminModeration.switch")))
        }
        switch try json.decode(String.self, at: "action") {
        case "lock": action = .lock(switching)
        case "suspend": action = .suspend(switching)
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.adminModeration.action")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let (name, switching): (String, ModerationSwitch) =
            switch action {
            case .lock(let value): ("lock", value)
            case .suspend(let value): ("suspend", value)
            }
        return ["user": user.jsonValue(), "action": .string(name), "switch": .string(switching.text)]
    }
}

/// What an administrator sets on a user.
package enum ModerationAction: Sendable, Equatable {
    /// The account's lock (`M_USER_LOCKED` for the user while on).
    case lock(ModerationSwitch)
    /// The account's suspension (`M_USER_SUSPENDED` for the user while on).
    case suspend(ModerationSwitch)
}

/// Whether a moderation is applied or lifted.
package enum ModerationSwitch: Sendable, Equatable {
    /// Applied.
    case on
    /// Lifted.
    case off

    /// The switch a server's `locked` or `suspended` member reports.
    package init(applied: Bool) {
        self = applied ? .on : .off
    }

    /// The request member.
    var applied: Bool {
        switch self {
        case .on: true
        case .off: false
        }
    }

    /// The payload text.
    var text: String {
        switch self {
        case .on: "on"
        case .off: "off"
        }
    }
}
