internal import FabricAPI
package import FabricCore
package import Foundation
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

    /// `init(_:)`, with the account limit the server refused for when the queued work kept it (C-303): its refusal then
    /// keeps whether the limit can be raised and its page, so the forms can say so.
    package init(_ reason: TerminalReason, limit: RefusalLimit?) {
        guard case .rejected(let code) = reason, code.rawValue == "M_USER_LIMIT_EXCEEDED", let limit else {
            self.init(reason)
            return
        }
        let info = limit.info.map(LimitInfo.init(text:)) ?? .absent
        self = .connection(.refused(.userLimitExceeded(UserLimit(info: info, upgrade: limit.raisable ? .raisable : .hard))))
    }
}

/// The sentences for the failures of the room forms (ES 1.8.11).
///
/// The server's refusals that a room form can explain get their own sentence; every other failure falls back to the
/// general sentence of `AuthCopy.connection`.
nonisolated package enum RoomAdminCopy {
    /// What a failure says; an account limit says "your server".
    package static func failure(_ failure: RoomAdminFailure) -> String {
        Self.failure(failure, server: "")
    }

    /// What a failure says; an account limit names `server`, the account's, where the caller knows it.
    package static func failure(_ failure: RoomAdminFailure, server: String) -> String {
        switch failure {
        case .storage: "Fabric could not save this on your Mac."
        case .heldNoConnection: L10n.roomAdminHeldNoConnection()
        case .connection(.refused(let kind)): accountLimit(failure, server: server) ?? refusal(kind)
        case .connection(let notice): AuthCopy.connection(notice)
        }
    }

    /// The page about the account limit a failure was refused for, an `http` or `https` URL the server sent
    /// (`info_uri`, DESIGN 3.21.3's Learn More); nil for any other failure or a limit without one.
    package static func limitPage(_ failure: RoomAdminFailure) -> URL? {
        guard case .connection(.refused(.userLimitExceeded(let limit))) = failure, case .page(let url) = limit.info else {
            return nil
        }
        return url
    }

    /// DESIGN 3.21.3's line for a request the server refused because the account reached a limit
    /// (`M_USER_LIMIT_EXCEEDED`), naming `server` ("your server" when it is not known), with "This limit can be raised."
    /// when the server says so; nil for any other failure. The line takes the place of the general refusal and its Try
    /// Again, since the same request would be refused again (C-303).
    package static func accountLimit(_ failure: RoomAdminFailure, server: String) -> String? {
        guard case .connection(.refused(let kind)) = failure, let raisable = Self.accountLimit(kind) else {
            return nil
        }
        let reached = "You've reached a limit on \(server.isEmpty ? "your server" : server)."
        return raisable ? reached + " This limit can be raised." : reached
    }

    /// Whether `kind` is an account limit, and whether the server says it can be raised; nil when it is not one. A
    /// refusal read back from a queued command keeps its code alone, so its limit cannot say whether it can be raised.
    private static func accountLimit(_ kind: MatrixErrorKind) -> Bool? {
        switch kind {
        case .userLimitExceeded(let limit): limit.upgrade == .raisable
        case .unrecognizedCode(let code) where code.rawValue == "M_USER_LIMIT_EXCEEDED": false
        default: nil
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
