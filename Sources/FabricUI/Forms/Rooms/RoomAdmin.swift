internal import FabricAPI
internal import FabricCore
package import FabricPresentation
internal import FabricStrings
package import FabricWork

/// Why a room administration request did not take effect, as the room forms show it: the request's own failure, or the
/// room's local store.
nonisolated package enum RoomAdminFailure: Sendable, Equatable {
    /// A request failed or was refused; the server's refusal keeps its code.
    case connection(ConnectionNotice)
    /// The account's store could not take the queued work.
    case storage
    /// It waited an hour without a connection and was held: nothing was done, and nothing will be by itself.
    case heldNoConnection

    /// What a queued command's terminal reason tells the user: the server's refusal keeps its code, and a request the
    /// server's facts withheld before it was sent reads as the refusal the server would have given (`M_FORBIDDEN`).
    package init(_ reason: TerminalReason) {
        switch reason {
        case .rejected(let code): self = .connection(.refused(MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code)))
        case .notPermittedByServer: self = .connection(.refused(.forbidden))
        case .gaveUp: self = .connection(.noAnswer)
        case .cancelled: self = .connection(.cancelled)
        case .localFault, .concurrentEditing, .preconditionFailed, .notConfirmed: self = .connection(.internalFault)
        }
    }
}

/// The sentences for the failures of the room forms (ES 1.8.11).
///
/// The server's refusals that a room form can explain get their own sentence; every other failure falls back to the
/// general sentence of `AuthCopy.connection`.
nonisolated package enum RoomAdminCopy {
    /// What a failure says.
    package static func failure(_ failure: RoomAdminFailure) -> String {
        switch failure {
        case .storage: "Fabric could not save this on your Mac."
        case .heldNoConnection: L10n.roomAdminHeldNoConnection()
        case .connection(.refused(let kind)): refusal(kind)
        case .connection(let notice): AuthCopy.connection(notice)
        }
    }

    /// An address that is not a valid room address.
    package static let invalidAddress = "That address is not valid."

    /// What the server's refusal says in the context of a room form.
    private static func refusal(_ kind: MatrixErrorKind) -> String {
        switch kind {
        case .forbidden, .unauthorized: "You are not allowed to do that here."
        case .roomInUse: "That address is already taken."
        case .badAlias: invalidAddress
        case .inviteBlocked: "That person does not accept invitations from you."
        case .notFound: "That does not exist, or you cannot see it."
        case .tooLarge: "That is too large for this server."
        case .limitExceeded: "The server asks you to slow down. Try again in a moment."
        case .userDeactivated: "That account has been deactivated."
        default: "The server refused the request."
        }
    }
}
