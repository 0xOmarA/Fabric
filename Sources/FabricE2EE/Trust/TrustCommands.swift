package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The trust commands of EI 1.34 that change a pin: `acknowledgeIdentityChange` (the user accepts the identity a
/// user now publishes, which releases sends the change blocked, C69) and `withdrawVerification` (the user takes
/// back a verification after confirming what is lost, E7). Both are local: the handler writes the pin in the
/// import transaction and creates no intent; an acknowledgement reopens the sends it unblocks there too.
///
/// ```swift
/// let command = try Command(PinCommand(.acknowledgeChange, user: bob), lane: .independent, origin: .ui)
/// _ = try await submitter.submit(command)
/// ```
package struct PinCommand: CommandPayload {
    /// `e2ee.pin`.
    package static let kind = CommandKindID("e2ee.pin")
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// What to do with the pin.
    package let action: PinAction
    /// Whose pin.
    package let user: UserId

    /// A command from its parts.
    package init(_ action: PinAction, user: UserId) {
        self.action = action
        self.user = user
    }

    /// Decodes `{"action": "acknowledge" | "withdraw", "user": id}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "action") {
        case "acknowledge": action = .acknowledgeChange
        case "withdraw": action = .withdrawVerification
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.pin.action")))
        }
        user = try json.decode(UserId.self, at: "user")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let name: JSONValue =
            switch action {
            case .acknowledgeChange: "acknowledge"
            case .withdrawVerification: "withdraw"
            }
        return ["action": name, "user": user.jsonValue()]
    }
}

/// What a pin command does.
package enum PinAction: Sendable, Equatable {
    /// `acknowledgeIdentityChange`: a changed pin becomes `pinned` on the published key.
    case acknowledgeChange
    /// `withdrawVerification`: a verified pin becomes `pinned`.
    case withdrawVerification
}

/// Applies a `PinCommand` in the import transaction; an acknowledged change reopens, in the same transaction, the
/// sends it alone blocked (EI 1.18, C69), so they go out without a retry.
package struct PinCommandHandler: CommandHandler {
    /// Reopens the sends the acknowledged pin no longer blocks.
    private let release: BlockedSendRelease

    /// A handler releasing blocked sends through `release`.
    package init(release: BlockedSendRelease) {
        self.release = release
    }

    /// Writes the pin; a pin not in a state the action applies to is left alone and logged. A withdrawn
    /// verification blocks nothing, so only an acknowledgement releases sends.
    package func handle(_ command: ImportedCommand<PinCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch command.payload.action {
        case .acknowledgeChange:
            guard case .written = try IdentityPins.acknowledge(command.payload.user, in: &txn) else {
                Self.logRefused()
                return
            }
            try release.release(in: &txn)
        case .withdrawVerification:
            if case .refused = try IdentityPins.withdraw(command.payload.user, in: &txn) {
                Self.logRefused()
            }
        }
    }

    /// Logs a command that found no pin it applies to.
    private static func logRefused() {
        Log.verification.notice("pin command found no pin in a state it applies to; nothing changed")
    }
}
