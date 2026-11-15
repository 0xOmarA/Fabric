package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricMedia
internal import AppKit
internal import FabricPresentation
internal import FabricJSON
package import FabricRuntime
package import FabricStore
package import FabricUI
internal import FabricWork
package import Foundation
internal import os

/// Settings › Accounts' own profile (ES 1.4.7 "profile photo, other profile fields", ES 3.2; R094, R163, owner decision
/// 7): the backend W14.9's Accounts form binds, without views. It shows the user's own display name, photo and shared
/// time zone as the server holds them (`GET /profile/{userId}`), says which of them the server lets the user change
/// (`AccountManagementPolicy`, owner decision 15), and changes them in the account's owner through `OwnerOperations`:
///
/// - the display name and its removal: `edge.profileEdit` of `displayname`; an empty name removes it where removal is
///   offered (v1.16);
/// - the photo: the picked picture rendered to at most 512 px and the server's `m.upload.size` (`ProfilePhotoRenderer`),
///   copied into the account's staging folder and uploaded and set by one durable `edge.profilePhoto` intent; removing
///   it is `edge.profileEdit`'s removal of `avatar_url`;
/// - "Share my time zone" (owner decision 7), off by default and offered only where the server lets the user set `m.tz`
///   (v1.16 and `m.profile_fields`): turning it on writes the Mac's time zone, turning it off removes the field, and a
///   change of this Mac's own time zone writes the new one only while the profile still shares the zone this Mac last
///   wrote (or, after a launch, this Mac's own zone, which it takes as its own). A zone set from another device is a
///   field other people see that only an act of the person changes: it is shown as it is (`zoneSetElsewhere`), with
///   "Use This Mac's Time Zone" (`useThisMacsTimeZone()`), and nothing writes over it on its own. Whether it is on is
///   what the server's profile holds, so every Mac of the user shows the same answer.
///
/// Each change refuses with a typed outcome and sends nothing when the policy withholds it, and the profile is read
/// again after each change and when a commit changes the user's own member events (another device renamed the user).
/// The reads are the account's shared `OwnProfileReads`, which the account's own name follows too, so a rename sends
/// one request for both, and Settings shows the profile the account already read rather than asking again.
///
/// ```swift
/// let profile = settings.profile
/// await profile.refresh()
/// if case .editable = profile.editability.displayName { _ = await profile.setDisplayName("Ada") }
/// ```
package final class ProfileSettings {
    /// Called after the profile or the editability changed (the Accounts form redraws).
    package var changed: () -> Void = {}
    /// What the backend works with.
    private let parts: ProfileParts
    /// The background work (the first reading and what follows a rename), counted in the account feed's census
    /// (backbone 6.4).
    private let tasks: ModelTasks
    /// The account's profile reads and their follower of the own member events.
    private let reads: OwnProfileReads
    /// The listening to `reads`, kept while the backend follows.
    private var listening: OwnProfileRegistration?
    /// The profile as last read.
    private var storedProfile = OwnProfileState.notLoaded
    /// What the server lets the user change, as last read.
    private var storedEditability = ProfileEditability.unknown
    /// Counts for tests and diagnostics.
    package private(set) var statistics = ProfileSettingsStatistics()
    /// The `m.tz` this Mac last wrote, or the shared zone it took as its own because it is this Mac's zone; nil while it
    /// wrote none and the profile shares another device's zone or none. Only while the profile shares this zone does a
    /// change of this Mac's time zone write the new one.
    private var ownZone: String?

    /// The backend over `parts`, reading through `reads` (the account's shared reads), or through reads of its own.
    package init(parts: ProfileParts, reads: OwnProfileReads? = nil) {
        self.parts = parts
        tasks = ModelTasks(census: parts.feed.census)
        self.reads = reads ?? OwnProfileReads(
                feed: parts.feed, read: { await parts.readProfile() }, stored: { await parts.storedMemberProfile() }, activations: .notFollowed)
    }

    /// The backend of one account: its owner's operations, which open a browser step's page through `opener`, and the
    /// account's reads, staging folder and stored facts.
    package static func composed(
        owner: OwnerAccess, readers: ReaderPool, feed: ChangeFeed, sender: any RequestSender, account: AccountKey, access: AccountAccess, user: UserId,
        homeserver: HomeserverURL, staging: AccountFolder, zone: @escaping @Sendable () -> TimeZone, opener: any BrowserPageOpener,
        reads: OwnProfileReads? = nil
    ) -> ProfileSettings {
        let facts = StoredPolicyFacts(readers: readers, access: access)
        return ProfileSettings(
            parts: ProfileParts(
                sender: sender, account: account, user: user,
                operations: OwnerOperations(
                    owner: owner, readers: readers, feed: feed, context: UIAContext(homeserver: homeserver, user: .user(user.rawValue)), opener: opener),
                permissions: ServerAccountPermissions(stored: facts, sender: sender, scope: .account(account)), limit: facts,
                staging: ProfilePhotoStaging(staging: staging), readers: readers, feed: feed, access: access, zone: zone),
            reads: reads)
    }

    /// The user's own profile as the server holds it.
    package var profile: OwnProfileState {
        storedProfile
    }

    /// Which fields the server lets the user change.
    package var editability: ProfileEditability {
        storedEditability
    }

    /// "Share my time zone": not offered, off, or on with the zone the profile shares.
    package var timeZoneSharing: TimeZoneSharing {
        guard case .member = parts.access else {
            return .needsFullAccount
        }
        switch editability.timeZone {
        case .managedByServer(let refusal): return .notOffered(refusal)
        case .unknown: return .notOffered(.capability(.profileFields))
        case .editable:
            guard case .loaded(let own) = profile, case .shared(let zone) = own.timeZone else {
                return .off
            }
            return .on(zone)
        }
    }

    /// Reads the policy and the profile again; writes nothing, whatever time zone the profile shares.
    package func refresh() async {
        await reload(.fresh)
    }

    /// Reads the policy, and the profile: `fresh` from the server, `known` as the account last read it (a read only
    /// when it has none).
    private func reload(_ reading: ProfileReading) async {
        let policy = await parts.permissions.policy(trace: TraceID.random())
        storedEditability = ProfileEditability(policy)
        storedProfile =
            switch reading {
            case .fresh: await reads.read(.asked)
            case .known: await reads.current()
            }
        adoptOwnZone()
        changed()
    }

    /// Shows the profile the account read and follows the account's own member events through the shared reads: a
    /// commit that changes the name they state reads the profile again, once for every surface that shows it, and the
    /// backend takes that read. The reads' follower subscribes, then notes the stored name, then reads, so a rename
    /// committed in between is in the read and a later one wakes it with a name that differs, so neither is missed.
    package func startFollowing() {
        let reads = reads
        listening = reads.observe { [weak self] state, occasion in
            self?.profileRead(state, occasion)
        }
        tasks.spawn { [weak self] in
            reads.startFollowing()
            await self?.reload(.known)
        }
    }

    /// Sets the display name; an empty one removes it.
    package func setDisplayName(_ text: String) async -> ProfileEditOutcome {
        guard !text.isEmpty else {
            return await removeDisplayName()
        }
        return await edit(.set(field: ProfileKey.displayName, value: .string(text)))
    }

    /// Removes the display name (`DELETE /profile/{userId}/displayname`, v1.16).
    package func removeDisplayName() async -> ProfileEditOutcome {
        await edit(.remove(field: ProfileKey.displayName))
    }

    /// Sets the photo to the picture at `file`, cropped to `crop` (the Photo sheet's square): rendered, staged and
    /// uploaded, then named in `avatar_url`. The decode, the crop, the scaling, the JPEG encodes and the staging write run
    /// on the concurrent pool (`prepare`), never on the main actor, so a large picture never stalls the window.
    package func setPhoto(_ file: URL, crop: ProfilePhotoCrop? = nil) async -> ProfileEditOutcome {
        guard case .member = parts.access else {
            return .needsFullAccount
        }
        if let refusal = await refusal(of: .set(field: ProfileKey.avatarURL, value: .string(""))) {
            return .notPermittedByServer(refusal)
        }
        let limit: Int64? =
            switch await parts.limit.storedUploadLimit() {
            case .bytes(let bytes): bytes
            case .unknown: nil
            }
        let id = IntentID.random()
        let photo: StagedPhoto
        switch await Self.prepare(file, crop: crop, limit: limit, staging: parts.staging, name: id.description) {
        case .staged(let staged): photo = staged
        case .unreadable: return .unreadableImage
        case .tooLarge: return .tooLarge
        case .notStaged: return .failed(.internalFault)
        }
        let end = await parts.operations.run(ProfilePhotoKind.self, id: id, payload: ProfilePhotoPayload(photo))
        switch StagedPictureUse(after: end) {
        case .spent: parts.staging.remove(photo)
        case .stillNeeded: break
        }
        if case .ended(.succeeded) = end {
            await reload(.fresh)
        }
        return ProfileEditOutcome(end)
    }

    /// Renders the picture at `file` (cropped to `crop`) under `limit` bytes and stages it as `name`, on the concurrent
    /// pool: the work of `setPhoto` that reads and writes files and encodes images. `working` runs first, where the work
    /// runs (tests record the thread).
    @concurrent
    nonisolated static func prepare(
        _ file: URL, crop: ProfilePhotoCrop?, limit: Int64?, staging: ProfilePhotoStaging, name: String, working: @Sendable () -> Void = {}
    ) async -> PreparedProfilePhoto {
        working()
        let rendered: RenderedProfilePhoto
        do throws(ProfilePhotoRenderingFailure) {
            rendered = try ProfilePhotoRenderer.render(.file(file), crop: crop, limit: limit)
        } catch {
            switch error {
            case .unreadable: return .unreadable
            case .tooLarge: return .tooLarge
            }
        }
        do throws(PhotoStagingFailure) {
            return .staged(try staging.stage(rendered.bytes, named: name, contentType: rendered.contentType))
        } catch {
            return .notStaged
        }
    }

    /// The picture at `file` as the Photo sheet shows it (its orientation applied, a preview's size), decoded on the
    /// concurrent pool; nil when it is not a picture Fabric reads.
    @concurrent
    nonisolated static func preview(of file: URL) async -> CGImage? {
        ProfilePhotoRenderer.preview(.file(file), side: Self.previewSide)
    }

    /// The longer side of the Photo sheet's preview, in pixels.
    nonisolated static let previewSide = 1_024

    /// Removes the photo (`DELETE /profile/{userId}/avatar_url`, v1.16).
    package func removePhoto() async -> ProfileEditOutcome {
        guard case .member = parts.access else {
            return .needsFullAccount
        }
        return await edit(.remove(field: ProfileKey.avatarURL))
    }

    /// Turns "Share my time zone" on (writes the Mac's time zone to `m.tz`) or off (removes the field).
    package func shareTimeZone(_ choice: TimeZoneChoice) async -> ProfileEditOutcome {
        guard case .member = parts.access else {
            return .needsFullAccount
        }
        switch choice {
        case .share: return await writeOwnZone(parts.zone())
        case .stopSharing:
            let outcome = await edit(.remove(field: ProfileKey.timeZone))
            if outcome == .done {
                ownZone = nil
            }
            return outcome
        }
    }

    /// "Use This Mac's Time Zone": the person replaces a zone set on another device with this Mac's (writes `m.tz`).
    package func useThisMacsTimeZone() async -> ProfileEditOutcome {
        guard case .member = parts.access else {
            return .needsFullAccount
        }
        return await writeOwnZone(parts.zone())
    }

    /// The zone the profile shares when another device set it, which this Mac never writes over on its own: shown as it
    /// is, with "Use This Mac's Time Zone"; nil while the profile shares this Mac's zone, the zone this Mac last wrote, or
    /// none.
    package var zoneSetElsewhere: TimeZone? {
        guard case .on(let shared) = timeZoneSharing, shared.identifier != ownZone, shared.identifier != parts.zone().identifier else {
            return nil
        }
        return shared
    }

    /// This Mac's time zone changed: a profile that shares the zone this Mac last wrote gets the new one; one that shares
    /// none, this zone already, or a zone another device set, gets nothing. The one write of `m.tz` the person did not
    /// ask for, and only of a value this Mac wrote.
    package func systemTimeZoneChanged() async -> ProfileEditOutcome? {
        guard case .on(let shared) = timeZoneSharing, shared.identifier == ownZone else {
            return nil
        }
        let current = parts.zone()
        guard current.identifier != shared.identifier else {
            return nil
        }
        Log.ui.notice("the shared time zone follows the Mac's")
        return await writeOwnZone(current)
    }

    /// Writes `zone` to `m.tz` as this Mac's own zone.
    private func writeOwnZone(_ zone: TimeZone) async -> ProfileEditOutcome {
        let outcome = await edit(.set(field: ProfileKey.timeZone, value: .string(zone.identifier)))
        if outcome == .done {
            ownZone = zone.identifier
            changed()
        }
        return outcome
    }

    /// Takes the shared zone as this Mac's own when this Mac wrote none yet and the zone is this Mac's zone (after a
    /// launch: the person shared it from this Mac, or another device shares the same zone, which it may then follow).
    private func adoptOwnZone() {
        guard ownZone == nil, case .loaded(let own) = storedProfile, case .shared(let zone) = own.timeZone, zone.identifier == parts.zone().identifier else {
            return
        }
        ownZone = zone.identifier
    }

    /// Runs `operation` in the owner unless the policy withholds it, then reads the profile again.
    private func edit(_ operation: ProfileEditOperation) async -> ProfileEditOutcome {
        if let refusal = await refusal(of: operation) {
            return .notPermittedByServer(refusal)
        }
        let end = await parts.operations.run(operation, responder: NoProfileChallenge())
        if case .ended(.succeeded) = end {
            await reload(.fresh)
        }
        return ProfileEditOutcome(end)
    }

    /// Why the server withholds `operation`, when it does; an undetermined answer lets the owner's send step decide.
    private func refusal(of operation: ProfileEditOperation) async -> ServerRefusal? {
        let policy = await parts.permissions.policy(trace: TraceID.random())
        if storedEditability != ProfileEditability(policy) {
            storedEditability = ProfileEditability(policy)
            changed()
        }
        if case .withheld(let refusal) = operation.permission(under: policy) {
            return refusal
        }
        return nil
    }

    /// A read of the shared reads ended: the backend shows it, writing nothing (a change another device made to the
    /// profile never moves the time zone it shares).
    private func profileRead(_ state: OwnProfileState, _ occasion: OwnProfileOccasion) {
        storedProfile = state
        adoptOwnZone()
        changed()
        if occasion == .renamed {
            statistics.renamesFollowed += 1
        }
    }
}

/// How `ProfileSettings` takes the profile when it reads the policy.
private enum ProfileReading {
    /// From the server now: after a change, or when asked to refresh.
    case fresh
    /// As the account last read it; read only when it has not.
    case known
}

/// Counts of one account's own profile backend.
nonisolated package struct ProfileSettingsStatistics: Sendable, Equatable {
    /// Changes of the name the own stored member events state that the profile followed with a read, counted once
    /// the read ended.
    package var renamesFollowed = 0
}

/// What `ProfileSettings` works with.
nonisolated package struct ProfileParts: Sendable {
    /// The request coordinator.
    package let sender: any RequestSender
    /// The account.
    package let account: AccountKey
    /// Its user.
    package let user: UserId
    /// Its operations in the owner.
    package let operations: OwnerOperations
    /// What its server allows.
    package let permissions: ServerAccountPermissions
    /// Its server's stored `m.upload.size`.
    package let limit: any StoredUploadLimitSource
    /// Where pictures wait for their upload.
    package let staging: ProfilePhotoStaging
    /// Its store's readers.
    package let readers: ReaderPool
    /// Its store's feed.
    package let feed: ChangeFeed
    /// Its access: a guest may change only its display name (`guest_access.md` lists no other profile field).
    package let access: AccountAccess
    /// The Mac's time zone now.
    package let zone: @Sendable () -> TimeZone

    /// Parts of one account.
    package init(
        sender: any RequestSender, account: AccountKey, user: UserId, operations: OwnerOperations, permissions: ServerAccountPermissions,
        limit: any StoredUploadLimitSource, staging: ProfilePhotoStaging, readers: ReaderPool, feed: ChangeFeed, access: AccountAccess,
        zone: @escaping @Sendable () -> TimeZone
    ) {
        self.sender = sender
        self.account = account
        self.user = user
        self.operations = operations
        self.permissions = permissions
        self.limit = limit
        self.staging = staging
        self.readers = readers
        self.feed = feed
        self.access = access
        self.zone = zone
    }

    /// `GET /profile/{userId}` of the account's own user.
    func readProfile() async -> OwnProfileState {
        await OwnProfileReads.profile(of: user, account: account, sender: sender)
    }

    /// The display name and photo the user's own stored member events state; none when they cannot be read.
    func storedMemberProfile() async -> StoredMemberProfile? {
        let user = self.user
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.profile(of: user, preferring: nil, in: snapshot) }.value
        } catch {
            Log.ui.error("the own member events could not be read: \(cases: error)")
            return nil
        }
    }
}

/// The user's own profile.
nonisolated package struct OwnProfile: Sendable, Equatable {
    /// `displayname`.
    package let displayName: String?
    /// `avatar_url`.
    package let avatar: MxcUri?
    /// `m.tz`.
    package let timeZone: SharedTimeZone

    /// A profile of its fields.
    package init(displayName: String?, avatar: MxcUri?, timeZone: SharedTimeZone) {
        self.displayName = displayName
        self.avatar = avatar
        self.timeZone = timeZone
    }
}

/// Where the own profile's read stands.
nonisolated package enum OwnProfileState: Sendable, Equatable {
    /// Not read yet.
    case notLoaded
    /// Read.
    case loaded(OwnProfile)
    /// The read failed.
    case failed(ConnectionNotice)
}

/// Which own profile fields the server lets the user change.
nonisolated package struct ProfileEditability: Sendable, Equatable {
    /// `displayname`.
    package let displayName: FieldEditability
    /// `avatar_url`.
    package let avatar: FieldEditability
    /// `m.tz`.
    package let timeZone: FieldEditability

    /// The editability `policy` gives.
    init(_ policy: AccountManagementPolicy) {
        displayName = policy.profileField(ProfileKey.displayName)
        avatar = policy.profileField(ProfileKey.avatarURL)
        timeZone = policy.profileField(ProfileKey.timeZone)
    }

    /// Before the facts were read.
    static let unknown = ProfileEditability(.unknown)
}

/// "Share my time zone".
nonisolated package enum TimeZoneSharing: Sendable, Equatable {
    /// Not offered: the server does not let the user set `m.tz`.
    case notOffered(ServerRefusal)
    /// Not offered to a guest, whose token may change only the display name (ES 1.4.7).
    case needsFullAccount
    /// Offered and off: the profile shares no time zone.
    case off
    /// On: the profile shares this time zone.
    case on(TimeZone)
}

/// The user's answer to "Share my time zone".
nonisolated package enum TimeZoneChoice: Sendable, Equatable {
    /// Share the Mac's time zone.
    case share
    /// Remove the shared time zone.
    case stopSharing
}

/// How an own profile change ended.
nonisolated package enum ProfileEditOutcome: Sendable, Equatable {
    /// The server applied it.
    case done
    /// The server's facts withhold it, for this reason: nothing was sent.
    case notPermittedByServer(ServerRefusal)
    /// The picture stays larger than the server's `m.upload.size` even at the smallest rendering: nothing was sent.
    case tooLarge
    /// The picked file is not an image.
    case unreadableImage
    /// A guest's token may change only the display name (`guest_access.md`; ES 1.4.7): nothing was sent.
    case needsFullAccount
    /// It failed.
    case failed(ConnectionNotice)

    /// The outcome of running the change in the owner.
    init(_ end: OwnerOperationEnd) {
        switch end {
        case .ended(.succeeded): self = .done
        case .ended(.failed(.notPermittedByServer)): self = .notPermittedByServer(.capability(.profileFields))
        case .ended(.failed(let reason)) where reason == ProfilePhotoKind.tooLarge: self = .tooLarge
        case .ended(.failed(let reason)): self = .failed(ConnectionNotice(reason))
        case .ended(.cancelled), .interrupted: self = .failed(.cancelled)
        case .ended(.authenticationUnavailable(let impasse)): self = .failed(.authenticationUnavailable(impasse))
        case .ended(.parked(.accountRestricted)): self = .failed(.accountRestricted(nil))
        case .ended(.parked): self = .failed(.sessionNeedsAttention)
        case .notOwned, .storeUnreadable: self = .failed(.internalFault)
        }
    }
}

/// Whether a photo intent's staged picture may be deleted once `setPhoto`'s run ended (EI 1.34, CR-W5-18: the staged
/// copy is deleted when the intent ends, and only then). The run's end is not always the intent's: a run whose task was
/// cancelled leaves the intent in the owner, queued behind another of `.serial(.accountSecurity)` or heading it, and
/// a park other than a restriction keeps it until the session or storage is back. Such an intent resumes with its
/// upload step reading the staged file, so deleting it then would make the intent fail or retry at the head of the lane
/// with no settings run left to remove it, holding every later account operation behind it.
nonisolated enum StagedPictureUse: Sendable, Equatable {
    /// No intent can read the picture again: it ended (the owner run removes a failed or restricted one, and the
    /// successful recording already deleted the file), it was never written, or this process never reached its owner.
    case spent
    /// The intent may still be live and will read the picture when it runs.
    case stillNeeded

    /// The use of the picture after a run of `ProfilePhotoKind` through `OwnerOperations.run(_:id:payload:)` ended with
    /// `end`. `notOwned` comes only before the intent is written there (the run never writes to the owner after its
    /// insert), so nothing names the picture; an unreadable store may have committed the intent, so its picture stays.
    /// A challenge no answer could finish ends `authenticationUnavailable` only after the run cancelled the intent.
    init(after end: OwnerOperationEnd) {
        switch end {
        case .ended(.succeeded), .ended(.cancelled), .ended(.authenticationUnavailable), .ended(.failed), .ended(.parked(.accountRestricted)):
            self = .spent
        case .interrupted(.held(.notWritten)), .notOwned:
            self = .spent
        case .ended(.parked), .interrupted(.held(.queued)), .interrupted(.held(.awaitingUser)), .interrupted(.mayHaveLeft), .storeUnreadable:
            self = .stillNeeded
        }
    }
}

/// The responder of a profile edit, which never asks: the access token authenticates it.
nonisolated private struct NoProfileChallenge: UIAResponder {
    /// Cancels: a stage asked of an access-token operation is a server's mistake, never something to answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}

/// What preparing a chosen picture for upload gave (`ProfileSettings.prepare`).
nonisolated enum PreparedProfilePhoto: Sendable {
    /// Rendered and staged for the intent.
    case staged(StagedPhoto)
    /// The file is not a picture ImageIO reads.
    case unreadable
    /// Even the smallest rendering is larger than the server's upload limit.
    case tooLarge
    /// The staging folder could not take it.
    case notStaged
}
