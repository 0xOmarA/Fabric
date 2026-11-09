package import FabricAPI
package import FabricCore

/// What a sign-in produced, as account creation takes it (EI 1.9, 1.36).
///
/// `AccountCreation.create(for:)` writes the registry row, the credentials and the binding from it: a guest's row and
/// token have access `guest` and its identity gate is confirmed from local evidence; a row that replaces a guest records
/// that guest in `replaces` and becomes `active` only in the compare-and-set that retires it.
///
/// ```swift
/// let account = try await creation.create(for: .guest(session, .typed(UserText("Ada"))))
/// ```
package enum AccountGrant: Sendable, Equatable {
    /// A full account's session from any sign-in method.
    case member(SignedInSession)
    /// A guest registration (`SignInFlows.signInAsGuest`, CR-W12-16) and the name typed on the guest page.
    case guest(GuestSession, GuestName)
    /// A full account's session that replaces a stored guest of the same user: a guest's upgrade answered on another
    /// device (`upgradedOnNewDevice`), or a member sign-in of the guest's user (EI 1.9). The row records the guest's key in
    /// `replaces` and becomes `active` in the compare-and-set that retires that guest (EI 1.8).
    case replacingGuest(SignedInSession, AccountKey)

    /// The homeserver of the grant.
    package var homeserver: HomeserverURL {
        switch self {
        case .member(let session), .replacingGuest(let session, _): session.homeserver
        case .guest(let session, _): session.homeserver
        }
    }

    /// The signed-in user.
    package var userId: UserId {
        switch self {
        case .member(let session), .replacingGuest(let session, _): session.userId
        case .guest(let session, _): session.userId
        }
    }

    /// The new device.
    package var deviceId: DeviceId {
        switch self {
        case .member(let session), .replacingGuest(let session, _): session.deviceId
        case .guest(let session, _): session.deviceId
        }
    }

    /// How the account signed in: the session's method; a guest's registration has no password (DESIGN 3.24.2).
    package var signIn: SignInMethod {
        switch self {
        case .member(let session), .replacingGuest(let session, _): session.signIn
        case .guest: .withoutPassword
        }
    }

    /// The account's access.
    package var access: AccountAccess {
        switch self {
        case .member, .replacingGuest: .member
        case .guest: .guest
        }
    }

    /// The guest the row replaces.
    package var replaces: RowReplacement {
        switch self {
        case .member, .guest: .original
        case .replacingGuest(_, let guest): .replacing(guest)
        }
    }

    /// What the creation transaction stores in `credentials`: a guest's token always comes from the legacy API.
    package var credentials: NewCredentials {
        switch self {
        case .member(let session), .replacingGuest(let session, _): session.credentials
        case .guest(let session, _): NewCredentials(api: .legacy, tokens: session.tokens, access: .guest)
        }
    }

    /// The name a guest typed on the guest page; `serverDefault` for every member grant.
    package var guestName: GuestName {
        switch self {
        case .member, .replacingGuest: .serverDefault
        case .guest(_, let name): name
        }
    }
}

/// The display name typed on the guest page (ES 1.4.7).
package enum GuestName: Sendable, Equatable {
    /// Nothing typed: the name the server gave the guest stays.
    case serverDefault
    /// Queued in the store's creation transaction as an `edge.profileEdit` intent (`set` of `displayname`), sent once the
    /// owner runs.
    case typed(UserText)
}
