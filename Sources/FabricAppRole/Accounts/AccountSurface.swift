package import FabricAccount
internal import FabricAPI
internal import FabricMedia
package import FabricCore
internal import FabricE2EE
internal import FabricNet
package import FabricPresentation
package import FabricRuntime
package import FabricSearch
package import FabricStore
package import FabricSync
package import FabricWork
internal import os
internal import Synchronization

/// One account as the window reads and writes it (backbone 3.4: any process reads the stores and submits commands):
/// the UI's reader pool and change feed, which outlive every handover, the relay that keeps the feed moving, history
/// and thread lists through the current lease, echoes from this process's submissions, the inbox and the store, and the send path.
///
/// Opening it reads nothing from the network and decrypts nothing (C74, C83): the pool is query-only over the store
/// the last owner wrote, so the first frame can be drawn from it before the runtime starts. It reads the store's version
/// before any model exists, which is where the relay's feed position starts: every model reads at that version or later.
///
/// ```swift
/// guard case .opened(let surface) = await AccountSurface.open(account, process: process) else { showUnavailable() }
/// group.addTask { await surface.relay.run() }
/// ```
nonisolated package struct AccountSurface: Sendable {
    /// The registry row.
    package let account: RegisteredAccount
    /// The UI's reader pool.
    package let readers: ReaderPool
    /// The feed the window's models subscribe to.
    package let feed: ChangeFeed
    /// Keeps `feed` moving across ownership changes.
    package let relay: AccountFeedRelay
    /// History through the current lease.
    package let pagination: LeasePagination
    /// Fetches by ID (reply targets, thread roots) through the current lease.
    package let events: LeaseEventLoading
    /// The server's reads through the current lease: a search page (DC 14.9) and the public rooms' reading (OWNER-5).
    package let serverSearch: LeaseServerSearch
    /// The threads panel's server thread lists through the current lease.
    package let threads: LeaseThreads
    /// The Mentions list's older mentions from the server through the current lease.
    package let mentions: LeaseOlderMentions
    /// The outgoing items timelines render after their live end.
    package let echoes: any EchoSource
    /// The account's outgoing repository itself, for what it counts across rooms (Sign Out's unsent sends).
    package let outgoing: OutgoingRepository
    /// The live byte counts of the echoes' uploads: the process's transfer board, which every account's uploads report
    /// to (ES 1.3.8, DESIGN 3.12.1).
    package let uploads: any UploadProgressSource
    /// The live byte counts of the originals the media viewer opens: the same board (DESIGN C71).
    package let downloads: any DownloadProgressSource
    /// The send path of composers: echo first, then the inbox.
    package let sends: SendSubmitter
    /// Every other command of the window, through the owner or this process's inbox writer.
    package let commands: AccountCommandSubmitter
    /// The backends of the room forms (New Room, Join Room, Room Info).
    package let forms: RoomFormBackends
    /// Links to rooms by alias and to rooms not joined.
    package let links: RoomLinks
    /// Following a room upgrade to its successor and back to its predecessor, with Go to New Room's gate (DC 9.8).
    package let upgrades: RoomUpgradeNavigation
    /// The account's media: its repository, cache and the preparer of files it sends.
    package let media: AccountMedia
    /// The backends of Invite, Report and the space explorer.
    package let admin: RoomAdminBackends
    /// The account's owner, while this process owns it.
    package let owner: OwnerAccess
    /// The account's room and people searches, reporting FTS5 damage to `searchDamage`.
    package let searches: AccountSearches
    /// The account's message search, from the process's engines (the switch read at launch), reporting damage to
    /// `searchDamage`: the window's only way to message search.
    package let messageSearch: AccountMessageSearch
    /// Where the searches report FTS5 damage: the rebuild request written through the account's owner (DC 14.8).
    package let searchDamage: AccountSearchDamage
    /// The server facts the store held when the surface opened: the first capabilities read their versions (ES 1.4.7).
    package let serverFacts: StoredServerFacts
    /// The account's typing and presence, over whichever lease this process holds (`AccountEphemeral`): what the room's
    /// typing line (`TypingModel`), the sidebar and the Details header read.
    package let ephemeral: AccountEphemeral
    /// The account's on-demand presence reads through its lease (none for a guest).
    package let presence: AccountPresenceReads
    /// Any room's notification state and the write of its setting: Hide Alerts, Notify for Every Message and the muted
    /// marks (PN 1.12, DESIGN 3.4, 3.13).
    package let notifications: RoomNotificationBackend
    /// Requests for a room's whole member list, which the member list and the composer's mention completion make on a
    /// lazily loaded room (DC 9.3 "fetch on open").
    package let memberLoading: AccountMemberLoading
    /// Any room's pinned list, Pin and Unpin, and the fetch of the pins the store lacks (DC 9.11; DESIGN 3.8.5, 3.13).
    package let pins: AccountPins
    /// The image packs the account uses in every room (`m.image_pack.rooms`; W14.7, W14.10).
    package let imagePacks: ImagePackPreferences
    /// Block and Unblock, and the account's ignored users (`m.ignored_user_list`).
    package let ignoredUsers: IgnoredUsersBackend
    /// Which activity lines show: Settings' choices and each conversation's (`app.fabric.activity_lines`, DESIGN 3.8.8).
    package var activityLines: ActivityLinesBackend {
        ActivityLinesBackend(
            readers: readers, commands: commands, follower: IntentFollower(readers: readers, feed: feed), owner: owner, inbox: inbox, followed: followedEdits)
    }
    /// The edits of the person's settings a pane follows, whose refusal it says at its control; the session's
    /// `RefusedSettingEdits` says every other refusal in the window's health footer.
    package let followedEdits: FollowedEdits
    /// The image-pack editor of the account's rooms (W14.10).
    package let packEditor: ImagePackEditorBackend
    /// The account's identity features through its owner: the identity question, lookups, invitations by address and
    /// the validation before a bind (EI 1.37; W14.9, W14.10).
    package let identity: AccountIdentity
    /// Settings › Notifications' list of other clients' pushers and the removal of one (PN pusher removal, DC 12.1).
    package let pushers: PusherSettings
    /// The process's clocks (backbone 3.7): what the window's composers measure keystrokes with and the account's
    /// typing ledger times pauses on, so a test's manual clock moves them.
    package let time: TimeSource
    /// Where a one-off location message reads this Mac's position (`AppSystem.location`).
    package let location: any LocationSource
    /// Closes what the surface opened for itself, once (`close()`).
    let closing: SurfaceClosing

    /// The account's inbox as this surface opened it, nil when it could not be opened. Followers read it to recognize a
    /// command whose import marker has been pruned.
    var inbox: InboxWriter? {
        closing.inbox
    }

    /// The account's key.
    package var key: AccountKey {
        account.key
    }

    /// A preview of rooms the account has not joined (ES 1.8.1, `room_previews.md`): summaries and peeks through the
    /// account's directory reader, whose summary request follows the server's versions, held in memory only; its reads
    /// count in the account's census.
    @MainActor
    package func makeRoomPreview() -> RoomPreviewModel {
        RoomPreviewModel(source: DirectoryReaderPreviews(reader: links.directory), time: time, census: feed.census)
    }

    /// The rooms the account shares with `user` (Shared Conversations, ES 1.8.1, `mutual_rooms.md`; R045, R091): the store's
    /// list at once and the server's pages through the account's directory reader, which asks only a server advertising
    /// v1.19 and only for an account `capabilities` let ask (a guest sends nothing, ES 1.4.7).
    package func mutualRooms(capabilities: AccountCapabilities) -> DirectoryReaderMutualRooms {
        DirectoryReaderMutualRooms(reader: links.directory, readers: readers, account: account.userId, capabilities: capabilities)
    }

    /// A Shared Conversations model of the rooms the account shares with `user`, over `mutualRooms(capabilities:)`.
    @MainActor
    package func makeMutualRooms(with user: UserId, capabilities: AccountCapabilities) -> MutualRoomsModel {
        MutualRoomsModel(user: user, source: mutualRooms(capabilities: capabilities), census: feed.census)
    }

    /// Opens the surface of `account` over `process`, or says why its store cannot be read.
    ///
    /// The store's sealing key is read first, off the main actor, within the launch path's 50 ms Keychain bound
    /// (backbone 6.2, `KeychainDeadline.launch`) and through EI's custody check, which publishes the key only for the
    /// store it is bound to; a key that answers later reaches the window through the relay, which then has every model
    /// read again, so rows that needed it stop showing placeholders.
    package static func open(_ account: RegisteredAccount, process: AppProcess) async -> AccountSurfaceOpening {
        let environment = process.environment
        let custody = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        let verdict = await custody.check(account.key, deadline: .launch)
        Log.launch.info("launch custody check: \(verdict.caseName, privacy: .public)")
        let accounts = process.runtime.accounts
        guard case .readers(let readers) = await accounts.readers(for: account.key) else {
            return await accounts.lastOpenWasBusy(account.key) ? .busy : .unavailable
        }
        let feed = ChangeFeed(census: environment.resources)
        let position = await FeedPosition.current(of: readers)
        let relay = AccountFeedRelay(
            account: account.key, ownership: process.runtime.coordinator, readers: readers, feed: feed, signals: process.signals,
            sealing: environment.custodian.sealingKey(for: account.key), time: environment.time, position: position)
        let device = OwnDevice(user: account.userId, device: account.deviceId, account: account.key)
        let pagination = LeasePagination(device: device, coordinator: process.runtime.coordinator, sender: environment.network.sender, time: environment.time)
        let events = LeaseEventLoading(account: account.key, coordinator: process.runtime.coordinator, sender: environment.network.sender, time: environment.time)
        let serverSearch = LeaseServerSearch(
            account: account.key, coordinator: process.runtime.coordinator, sender: environment.network.sender, time: environment.time)
        let threads = LeaseThreads(device: device, coordinator: process.runtime.coordinator, sender: environment.network.sender, time: environment.time)
        let mentions = LeaseOlderMentions(
            account: account.key, coordinator: process.runtime.coordinator, sender: environment.network.sender, time: environment.time)
        let commands = AccountCommandSubmitter(account: account.key, accounts: accounts)
        let directory = DirectoryReader(device: device, sender: environment.network.sender, versions: .recorded(StoredServerVersions(readers: readers)))
        let facts = await Self.serverFacts(of: readers)
        let media = AccountMedia(account: account, environment: environment, readers: readers, feed: feed, facts: facts, shared: process.media)
        let links = RoomLinks(directory: directory, user: account.userId, readers: readers, feed: feed, commands: commands)
        let owner = OwnerAccess(
            account: account.key, coordinator: process.runtime.coordinator, attention: process.environment.attention, time: environment.time,
            feed: feed)
        let forms = RoomFormBackends(
            user: account.userId, commands: commands, readers: readers, feed: feed, owner: owner, directory: directory, media: media,
            outcomeClock: environment.time.continuous)
        let searchDamage = AccountSearchDamage(account: account.key, coordinator: process.runtime.coordinator)
        let searches = AccountSearches(
            account: account.key, user: account.userId, readers: readers, sender: environment.network.sender, damage: searchDamage)
        let coordinator = process.runtime.coordinator
        let key = account.key
        let messageSearch = AccountMessageSearch(
            AccountSearchParts(
                user: account.userId, readers: readers, damage: searchDamage,
                searchFile: { await coordinator.runtime(of: key)?.searchFile }),
            configuration: environment.search)
        let admin = RoomAdminBackends(
            account: account.key, user: account.userId, commands: commands, readers: readers, feed: feed, sender: environment.network.sender,
            owner: owner, time: environment.time, searches: searches, directory: directory)
        let submissions = OutgoingSubmissions()
        let followedEdits = FollowedEdits()
        let (echoes, inbox) = await Self.echoes(of: account.key, readers: readers, submissions: submissions, environment: environment)
        return .opened(
            AccountSurface(
                account: account, readers: readers, feed: feed, relay: relay, pagination: pagination, events: events, serverSearch: serverSearch,
                threads: threads, mentions: mentions, echoes: echoes, outgoing: echoes, uploads: process.uploads,
                downloads: process.downloads,
                sends: SendSubmitter(submitter: commands, submissions: submissions), commands: commands, forms: forms,
                links: links, upgrades: RoomUpgradeNavigation(directory: directory, user: account.userId, readers: readers, feed: feed, commands: commands),
                media: media,
                admin: admin,
                owner: owner, searches: searches, messageSearch: messageSearch, searchDamage: searchDamage, serverFacts: facts,
                ephemeral: environment.ephemeral.relay(for: account.key),
                presence: AccountPresenceReads(account: account.key, coordinator: process.runtime.coordinator),
                notifications: RoomNotificationBackend(
                    user: account.userId, readers: readers, feed: feed, commands: commands, owner: owner, inbox: inbox, followed: followedEdits),
                memberLoading: AccountMemberLoading(commands: commands),
                pins: AccountPins(user: account.userId, readers: readers, commands: commands, events: events),
                imagePacks: ImagePackPreferences(readers: readers, commands: commands),
                ignoredUsers: IgnoredUsersBackend(ownUser: account.userId, readers: readers, feed: feed, commands: commands, owner: owner,
                                                  inbox: inbox, followed: followedEdits),
                followedEdits: followedEdits,
                packEditor: ImagePackEditorBackend(device: device, readers: readers, commands: commands, coordinator: process.runtime.coordinator),
                identity: AccountIdentity(owner: owner, commands: commands), pushers: PusherSettings(directory: directory, commands: commands),
                time: environment.time, location: process.system.location,
                closing: SurfaceClosing(inbox: inbox, live: environment.resources.counter(Self.liveSurfaces))))
    }

    /// The surfaces opened and not closed (`app.accountSurfaces`, backbone 6.4): a surface counts from its open to its
    /// `close()`.
    package static let liveSurfaces = CensusName("app.accountSurfaces")

    /// Closes the surface for good, once (later calls do nothing): the inbox its echoes read is closed, and the surface no
    /// longer counts in `app.accountSurfaces`. The composition closes a surface it opened and did not keep (the account
    /// left during the open, or another open of it finished first) and the surface of an account that left, once its
    /// helpers stopped; its echoes then read only the submissions and the store.
    package func close() async {
        await closing.close()
        releaseMediaFiles()
    }

    /// Deletes every decrypted or rewritten file the account's media made that is still in the temporary area: the
    /// copies its viewers, decodes and saves still hold (ES 1.5.6). The account leaving (sign-out, removal) and the app's
    /// quit call it; a copy the user saved with Save to File… is elsewhere and stays.
    package func releaseMediaFiles() {
        let removed = media.temporary.removeAll()
        if removed > 0 {
            Log.media.notice("removed \(removed, privacy: .public) temporary plaintext files of an account's media")
        }
    }

    /// The account's stored server facts, read from the store the last owner wrote so the first media request already
    /// uses the endpoints they imply (C92); a store that cannot answer starts the media as if nothing were recorded, and
    /// the repository's follower applies the facts once they can be read.
    private static func serverFacts(of readers: ReaderPool) async -> StoredServerFacts {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
        } catch {
            Log.launch.error("stored server facts unreadable: \(cases: error)")
            return .neverRecorded
        }
    }

    /// The repository of outgoing items: submissions, then the account's inbox, then the store; without the inbox
    /// (it cannot be opened now) submissions and the store still render.
    private static func echoes(
        of account: AccountKey, readers: ReaderPool, submissions: OutgoingSubmissions, environment: RuntimeEnvironment
    ) async -> (OutgoingRepository, InboxWriter?) {
        let store = StoreLocation(root: environment.paths, account: account)
        do {
            let modules = try SchemaModuleSet.inbox
            let inbox = try await InboxWriter.open(
                store.paths, profile: .app, sealing: environment.custodian.sealingKey(for: account), modules: modules)
            return (OutgoingRepository(readers: readers, submissions: submissions, inbox: .inbox(inbox)), inbox)
        } catch {
            Log.ui.error("the inbox could not be opened for echoes: \(cases: error)")
            return (OutgoingRepository(readers: readers, submissions: submissions, inbox: .none), nil)
        }
    }
}

/// What an account surface opened for itself and closes once: the inbox its echoes read, and its count in the census.
nonisolated final class SurfaceClosing: Sendable {
    /// The inbox, when it could be opened.
    let inbox: InboxWriter?
    /// `app.accountSurfaces`.
    private let live: LiveCounter
    /// Whether `close()` ran.
    private let closed = Atomic<Bool>(false)

    /// Counts one more open surface in `live`, which owns `inbox`.
    init(inbox: InboxWriter?, live: LiveCounter) {
        self.inbox = inbox
        self.live = live
        live.opened()
    }

    /// Closes the inbox and stops counting the surface; only the first call does anything.
    func close() async {
        guard !closed.exchange(true, ordering: .acquiringAndReleasing) else {
            return
        }
        await inbox?.database.close()
        live.closed()
    }
}

/// What opening an account's surface found.
nonisolated package enum AccountSurfaceOpening: Sendable {
    /// The surface.
    case opened(AccountSurface)
    /// The store cannot be read now (missing, damaged, sealing key unavailable): the window shows that state (C81).
    case unavailable
    /// Another process holds the store past the readers' busy wait (N28L-26): it can be read once that process lets go.
    case busy
}

/// The window's commands of one account: the owner's submitter while this process owns it, otherwise an inbox writer of
/// this process (`ProcessAccounts`), looked up at each submit so a handover never strands a command.
nonisolated package struct AccountCommandSubmitter: CommandSubmitter {
    /// The account.
    private let account: AccountKey
    /// The process's account access.
    private let accounts: ProcessAccounts

    /// A submitter of `account`'s commands through `accounts`.
    package init(account: AccountKey, accounts: ProcessAccounts) {
        self.account = account
        self.accounts = accounts
    }

    /// Records `command` in the account's inbox; a missing inbox is a storage failure the producer reports.
    package func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        guard case .submitter(let submitter) = await accounts.submitter(for: account) else {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "the account's inbox cannot be opened")))
        }
        return try await submitter.submit(command)
    }
}
