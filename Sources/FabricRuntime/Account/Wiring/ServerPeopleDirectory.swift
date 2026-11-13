package import FabricAPI
package import FabricCore
package import FabricSearch
package import FabricAccount

/// The server side of FabricSearch's people search for one account (DC 14.6, SEARCH-06): `POST
/// /user_directory/search` for the directory and `GET /profile/{userId}` for the lookup that makes a typed user ID
/// always yield that user, both through the request coordinator.
///
/// Profile lookups carry the coordinator's negative cache under `NegativeCacheKey.profile` (ES 1.3.5, `profile.yaml`
/// "read with negative cache"), so a user the server does not know, or whose server keeps failing, is answered from
/// the cache while typing instead of being requested on every keystroke; a remote user's lookup names that user's
/// server for the per-server breakers, because the homeserver answers it over federation. Both reads fail at once
/// while offline: the local people stay on screen and the failure is reported once (SEARCH-10), rather than the
/// suggestions waiting for a network path.
///
/// ```swift
/// let people = PeopleSearch(directory: DirectorySearch(readers: readers, damage: sink), server: ServerPeopleDirectory(account: key, user: me, sender: sender))
/// ```
package struct ServerPeopleDirectory: PeopleDirectorySource {
    /// The account whose credentials the requests use.
    private let account: AccountKey
    /// The account's user, whose server is the homeserver.
    private let user: UserId
    /// The request coordinator.
    private let sender: any RequestSender

    /// The directory of `account`, whose user is `user`, read through `sender`.
    package init(account: AccountKey, user: UserId, sender: any RequestSender) {
        self.account = account
        self.user = user
        self.sender = sender
    }

    /// Up to `limit` people of the server's user directory matching `term`.
    package func searchDirectory(_ term: UserText, limit: Int) async throws(PeopleDirectoryFailure) -> [DirectoryPerson] {
        let request = SearchUserDirectoryRequest(searchTerm: term.revealForDisplay(), limit: Int64(clamping: limit))
        let options = ReadOptions(
            base: SendOptions(priority: .userInitiated, whenOffline: .failImmediately, trace: .random()), retry: .waitOutRateLimits)
        do {
            let received = try await sender.read(SearchUserDirectory(request: request), scope: .account(account), options: options)
            return received.value.results.map {
                DirectoryPerson(user: $0.userId, displayName: $0.displayName.map(UserText.init), photo: $0.avatarUrl.flatMap { try? MxcUri($0) })
            }
        } catch {
            throw Self.directoryFailure(error)
        }
    }

    /// The profile of `user`: found with its display name, unknown to the server (`M_NOT_FOUND`), or failed.
    package func profile(of user: UserId) async -> ProfileLookup {
        await profileWithPhoto(of: user).lookup
    }

    /// The profile of `user` with the photo and the time zone the same answer names (`avatar_url`, `m.tz`), so a person
    /// page names, pictures and dates the person from one profile: no photo and no zone when the lookup did not find the
    /// user or the profile has none. Whether the zone may be shown (v1.16) is the caller's decision.
    package func profileWithPhoto(of user: UserId) async -> ServerProfile {
        let dependency: RemoteDependency = user.server == self.user.server ? .homeserverOnly : .remoteServer(user.server)
        let options = ReadOptions(
            base: SendOptions(priority: .userInitiated, dependency: dependency, whenOffline: .failImmediately, trace: .random()),
            negativeCaching: .key(.profile(user)))
        do {
            let received = try await sender.read(GetUserProfile(userId: user), scope: .account(account), options: options)
            return ServerProfile(
                lookup: .found(received.value.displayname.map(UserText.init)), photo: received.value.avatarUrl,
                timeZone: SharedTimeZone(profileValue: received.value.mTz))
        } catch {
            return ServerProfile(lookup: Self.lookup(error), photo: nil)
        }
    }

    /// The time zone `user` shares in their profile (`m.tz`, owner decision 7), for their details' local time: read
    /// through the same profile request as the name, so a server that answers the profile answers this too.
    package func sharedTimeZone(of user: UserId) async -> TimeZoneLookup {
        let dependency: RemoteDependency = user.server == self.user.server ? .homeserverOnly : .remoteServer(user.server)
        let options = ReadOptions(
            base: SendOptions(priority: .userInitiated, dependency: dependency, whenOffline: .failImmediately, trace: .random()),
            negativeCaching: .key(.profile(user)))
        do {
            let received = try await sender.read(GetUserProfile(userId: user), scope: .account(account), options: options)
            return .found(SharedTimeZone(profileValue: received.value.mTz))
        } catch {
            switch Self.lookup(error) {
            case .notFound: return .notFound
            case .cancelled: return .cancelled
            case .failed(let failure): return .failed(failure)
            case .found: return .found(.notShared)
            }
        }
    }

    /// The people search failure of a directory request's failure.
    private static func directoryFailure(_ failure: NetworkFailure) -> PeopleDirectoryFailure {
        guard let failureClass = failure.failureClass else {
            return .cancelled
        }
        return .failed(failureClass)
    }

    /// The lookup a profile request's failure means: only `M_NOT_FOUND` says the user does not exist; a refusal of
    /// another kind (a server that limits profile lookups to users sharing a room answers `M_FORBIDDEN`) is a failed
    /// lookup of a user who may well exist.
    private static func lookup(_ failure: NetworkFailure) -> ProfileLookup {
        if case .rejected(.notFound, _) = failure {
            return .notFound
        }
        guard let failureClass = failure.failureClass else {
            return .cancelled
        }
        return .failed(failureClass)
    }
}

/// A profile lookup with the photo its answer names.
package struct ServerProfile: Sendable, Equatable {
    /// The lookup: found with the display name, not found, failed or cancelled.
    package let lookup: ProfileLookup
    /// The profile's `avatar_url`, when the lookup found one.
    package let photo: MxcUri?
    /// The time zone the profile shares (`m.tz`); not shared when the lookup found none.
    package let timeZone: SharedTimeZone

    /// A profile of these parts.
    package init(lookup: ProfileLookup, photo: MxcUri?, timeZone: SharedTimeZone = .notShared) {
        self.lookup = lookup
        self.photo = photo
        self.timeZone = timeZone
    }

    /// This profile without its time zone: read from a server that defines no `m.tz` (before v1.16).
    package var withoutTimeZone: ServerProfile {
        ServerProfile(lookup: lookup, photo: photo)
    }
}

/// What a profile's time zone read found.
package enum TimeZoneLookup: Sendable, Equatable {
    /// The profile, and what it shares.
    case found(SharedTimeZone)
    /// The server does not know the user (`M_NOT_FOUND`).
    case notFound
    /// The read failed.
    case failed(FailureClass)
    /// The read was cancelled.
    case cancelled
    /// Not read: the account's server advertises no v1.16, which defines `m.tz`.
    case beforeProfileFields
}
