package import FabricCore
internal import FabricPresentation
internal import FabricProtocol
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// Settings › Accounts' "Show when I'm online" (`presence.md`, DC 12.1 `sync.presence`; R095, DESIGN 3.24.2): the
/// backend W14.9's checkbox binds, without views, offered to members and guests alike (a guest's choice rides on
/// `/sync` as `set_presence`, ES 1.4.7).
///
/// The choice is the account's `presence_outbox` row (`PresenceOutbox.chosen`, `online` until the user chooses), read
/// when the setting starts following and again at every commit of the account's feed, so a choice made on this Mac's
/// other windows or recorded after a relaunch shows as stored. Turning it off submits `sync.setPresence` with
/// `offline` through the account's inbox, which the owner imports: the app's `/sync` requests send
/// `set_presence=offline` from then on, and a full account also publishes it; turning it on submits `online`. The
/// status message is left as it is.
///
/// A saved status message is a command of its own that carries no presence: the owner keeps the presence the outbox
/// holds when it imports it, and the inbox imports in the order the commands were recorded, so a status saved while
/// the checkbox is being turned off never turns presence back on, whatever the store held when the status was saved.
///
/// The Status field shows the account's status as the server last reported it (`m.presence`'s `status_msg` for the
/// account's own user, read once on demand when the setting starts following), so a status set in another client shows
/// here; a status Fabric recorded shows from the outbox until the server reports another. Whichever of the two changed
/// last wins; the server's first report wins over the outbox's first read.
///
/// Whether the server keeps presence at all is read from what it does, since no spec version publishes it (no
/// capability, no `/versions` flag): a server that refuses the account's own presence read (`M_FORBIDDEN`, tuwunel with
/// presence off), or that answers it `offline` after a `/sync` of this session asked to be online or away while the
/// person shows when they are online (Synapse with presence off accepts and drops every update and reports everyone
/// offline), has it switched off; any report of someone online or away, or a read of the account's own presence as
/// online or away, says it keeps it. While it is switched off `showOnline` reads `notKeptByServer`, so no presence
/// control is offered and no one's presence is shown. It is read again each time Settings opens on the account
/// (`recheck()`), so a server that switches presence on brings the controls back.
///
/// The setting's commands reach the inbox one at a time, in the order the user made them. Every imported command
/// raises the outbox row's revision by one, so the setting knows the revision the row reaches once all of its
/// recorded commands are imported; until then, and while a command is being recorded, reads show the user's own
/// choice and message rather than an older stored one, so the checkbox and the field never flip back.
///
/// ```swift
/// let presence = settings.presence
/// presence.startFollowing()
/// _ = await presence.setShowOnline(false)
/// ```
package final class PresenceSetting {
    /// Called after `showOnline` changed (the checkbox redraws).
    package var changed: () -> Void = {}
    /// The account's store.
    private let readers: ReaderPool
    /// The account's feed, whose commits read the choice again.
    private let feed: ChangeFeed
    /// The account's inbox.
    private let commands: any CommandSubmitter
    /// The follower, counted in the account feed's census (backbone 6.4).
    private let tasks: ModelTasks
    /// The choice as last read, or as the user just made it; `notKeptByServer` while the server has presence switched
    /// off.
    package var showOnline: OnlineVisibility {
        if case .switchedOff = serverPresence {
            return .notKeptByServer
        }
        return choice
    }
    /// The choice as last read, or as the user just made it.
    private var choice = OnlineVisibility.notRead
    /// What the account's server does with presence, as last judged.
    package private(set) var serverPresence = ServerPresence.unknown
    /// Whether this session's sync engine has applied a response (its stream `live`): the server has taken a
    /// `set_presence` of this session, so the answer to an own presence read asked from then on (never one joined to a
    /// read asked earlier) shows whether it keeps what the app sends.
    private var syncedThisSession = false
    /// Whether the startup probe found no lease here and nothing has read since (N28L-34).
    private var probeFoundNoLease = false
    /// Whether the setting follows the store and the server already: following starts once, however often it is asked
    /// (the account's settings start it when first asked for, and Settings' account panes ask again).
    private var following = false
    /// The status message as last read, or as the user just set it; nil until read.
    package private(set) var statusMessage: String?
    /// The message the user set that the store may not hold yet.
    private var pendingStatus: String?
    /// The user's last choice, which the store may not hold yet: set when the user makes it, before its command is
    /// submitted, so reads that still show an earlier choice are not shown while the owner imports the command.
    private var pending: OnlineVisibility?
    /// The last choice whose command was recorded and may not be imported yet: what `pending` falls back to when a
    /// later choice cannot be recorded.
    private var recorded: OnlineVisibility?
    /// The revision the outbox row reaches once every command the setting recorded is imported; nil when none waits.
    private var awaited: OutboxRevision?
    /// The stored choice as last read.
    private var stored = OnlineVisibility.notRead
    /// How many choices the user made, so a choice whose command failed gives way to the one before it only when no
    /// later choice was made.
    private var choices = 0
    /// How many times the shown choice changed after it was first read: the first read (from `notRead`) is not a change.
    private var choiceRevision = 0
    /// Runs once the stored choice was read and before it is shown (`read`); nothing in the app. Tests hold the first
    /// read here, so the server's presence is asked while the choice is not read yet.
    package var choiceRead: @MainActor () async -> Void = {}
    /// Whether one of the setting's commands is being submitted.
    private var submitting = false
    /// The submissions waiting for the one being submitted, oldest first.
    private var turns: [TrackedResumer<Void, Never>] = []
    /// Counts for tests and diagnostics.
    package private(set) var statistics = PresenceSettingStatistics()
    /// The account's own presence as the server reports it, when followed (a full account's).
    private let reports: OwnPresenceReports?
    /// The message the outbox held at its last read; nil before the first.
    private var outboxMessage: String?
    /// The message the server reported last for the account; nil before its first report.
    private var reportedMessage: String?
    /// The message shown while nothing the user set waits: whichever of the outbox's and the server's changed last.
    private var latestMessage: String?
    /// Whether the account's own status could not be read: the server's own presence read failed while no report,
    /// nothing the user set and no status of the outbox gave it, so an empty status would be a guess (C-287: Settings
    /// showed an empty Status field as if the account had none).
    package private(set) var statusUnread = false

    /// The setting of the account whose store `readers` and `feed` reach, submitting through `commands`, showing the
    /// status the server reports in `reports` when given.
    package init(readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, reports: OwnPresenceReports? = nil) {
        self.readers = readers
        self.feed = feed
        self.commands = commands
        self.reports = reports
        tasks = ModelTasks(census: feed.census)
    }

    /// Stops following the stored choice and the server's reports (the account left).
    package func stopFollowing() {
        tasks.cancelAll()
        following = false
    }

    /// The follower's tasks still running (tests check it returns to zero once stopped).
    package var runningTasks: Int {
        tasks.count
    }

    /// Reads the stored choice now and after every commit of the account's feed. It subscribes before the first read,
    /// so a choice committed in between wakes it. With `reports`, it also follows the server's reports of the account's
    /// own presence and asks the server for it once, and once more when this session's sync engine first applies a
    /// response, unless the server already showed it keeps presence. A second call while following changes nothing.
    package func startFollowing() {
        guard !following else {
            return
        }
        following = true
        statistics.followerStarts += 1
        let subscription = feed.subscribeToEveryCommit()
        tasks.spawn { [weak self] in
            await self?.read()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.read()
            }
        }
        guard let reports else {
            return
        }
        let standing = reports.syncChanges()
        tasks.spawn { [weak self] in
            if reports.synced() {
                await self?.synced()
                return
            }
            for await _ in standing {
                if reports.synced() {
                    await self?.synced()
                    return
                }
                await self?.probeAgainWithoutLease()
            }
        }
        let changes = reports.ephemeral.changes()
        tasks.spawn { [weak self] in
            self?.takeReport()
            for await _ in changes {
                self?.takeReport()
            }
        }
        tasks.spawn { [weak self] in
            await self?.startupProbe()
        }
    }

    /// The follower's first probe. Asked before this process holds the account's lease, it reads nothing (`notOwnedHere`)
    /// and sends no request; it is then asked again at each change of the account's stream standing (the lease starting
    /// is one) by the loop that waits for the first sync, until it reads or that sync's own probe takes over
    /// (`synced()`). Before, a probe that lost the race with the lease was not asked again until the first sync, and the
    /// person's status and presence controls waited for it (N28L-34, on a loaded Mac).
    private func startupProbe() async {
        probeFoundNoLease = await probe() == .notOwnedHere
    }

    /// Asks the startup probe again if it found no lease and nothing has read since.
    private func probeAgainWithoutLease() async {
        guard probeFoundNoLease, !syncedThisSession else {
            return
        }
        probeFoundNoLease = await probe() == .notOwnedHere
    }

    /// This session's sync engine applied its first response: the server is asked again, now that it took this
    /// session's `set_presence`.
    private func synced() async {
        guard !syncedThisSession else {
            return
        }
        syncedThisSession = true
        guard serverPresence != .kept else {
            return
        }
        await probe()
    }

    /// Reads the person's choice from the account's store again: Account Information's Try Again after it could not be read.
    package func reread() {
        tasks.spawn { [weak self] in
            await self?.read()
        }
    }

    /// Asks the server again whether it keeps presence (Settings opened on the account): the own presence is read once
    /// more and judged as `probe()` judges it.
    package func recheck() {
        guard reports != nil else {
            return
        }
        tasks.spawn { [weak self] in
            self?.statistics.settingsRechecks += 1
            await self?.probe()
        }
    }

    /// Reads the account's own presence from the server and judges what the server does with presence: a refusal
    /// switches it off; an answer of online or away keeps it; an answer of offline switches it off only when the read
    /// was asked after a `/sync` of this session asked to be online or away (the person shows when they are online),
    /// since an answer from before may say only that the account was not online yet; the entry it reads may be a report
    /// that arrived after the read was asked, which is as late. The choice it judges by is the one the person had when the
    /// read was asked, and only while it has not changed since (its first read, from not read, is no change): an
    /// "offline" read while the person was hidden says nothing about the server, whatever the person chose while it was
    /// in flight; one asked before the choice was read, with the person shown once it is, does.
    @discardableResult
    private func probe() async -> ProbeEnd {
        guard let reports else {
            return .read
        }
        let afterSync = syncedThisSession
        let askedWhileHidden = choice == .hidden
        let choicesAtAsk = choices
        let revisionAtAsk = choiceRevision
        let outcome = await reports.refresh(afterSync ? .askedAnew : .joiningAnyUnderWay)
        let shownThroughout = !askedWhileHidden && choice == .shown && choices == choicesAtAsk && choiceRevision == revisionAtAsk
        let state = reports.ephemeral.snapshot().presence[reports.user]?.state.map(PresenceState.init(wireValue:))
        switch outcome {
        case .read(.refused):
            judge(.switchedOff(.refused))
        case .read(.merged), .read(.olderThanKnown):
            switch state {
            case .online?, .unavailable?: judge(.kept)
            // The entry read now is this answer or a report that arrived after the read was asked (`olderThanKnown`,
            // also when the clock has not moved since the last read): either way the server's word after this
            // session's sync.
            case .offline? where afterSync && shownThroughout: judge(.switchedOff(.readBackOffline))
            case .offline?, .unknown?, nil: break
            }
        case .read(.unavailable):
            if reportedMessage == nil, pendingStatus == nil, (outboxMessage ?? "").isEmpty {
                markStatusUnread(true)
            }
        case .notOwnedHere:
            return .notOwnedHere
        case .notOffered:
            break
        }
        return .read
    }

    /// How one probe ended: it read (or the account has no presence), or nothing was read because this process does not
    /// hold the account's lease yet.
    private enum ProbeEnd {
        /// Read, or nothing to read for this account.
        case read
        /// Not read: the lease is not up here.
        case notOwnedHere
    }

    /// Records whether the status could not be read, telling the views when it changed.
    private func markStatusUnread(_ unread: Bool) {
        guard unread != statusUnread else {
            return
        }
        statusUnread = unread
        changed()
    }

    /// Shows what the server does with presence, telling the views when it changed.
    private func judge(_ next: ServerPresence) {
        guard next != serverPresence else {
            return
        }
        serverPresence = next
        changed()
    }

    /// Takes the server's latest report of the account's own status when it changed; a report of anyone online or
    /// away says the server keeps presence.
    private func takeReport() {
        guard let reports else {
            return
        }
        let presence = reports.ephemeral.snapshot().presence
        let someoneActive = presence.values.contains { report in
            switch report.state.map(PresenceState.init(wireValue:)) {
            case .online?, .unavailable?: true
            case .offline?, .unknown?, nil: false
            }
        }
        if someoneActive {
            judge(.kept)
        }
        guard let report = presence[reports.user] else {
            return
        }
        markStatusUnread(false)
        let message = report.statusMessage ?? ""
        guard message != reportedMessage else {
            return
        }
        reportedMessage = message
        latestMessage = message
        applyStatus(pendingStatus ?? message)
    }

    /// Records the user's choice: shown online (`online`) or offline (`offline`). The choice holds from now on; one
    /// that could not be recorded gives way to the last choice that was, or to the stored one.
    package func setShowOnline(_ show: Bool) async -> PresenceChoiceOutcome {
        let choice: OnlineVisibility = show ? .shown : .hidden
        choices += 1
        let made = choices
        pending = choice
        await takeTurn()
        defer { endTurn() }
        do throws(CommandSubmitFailure) {
            try await submit(SetPresenceCommand(presence: Self.presence(of: choice)))
        } catch {
            Log.ui.error("the presence choice could not be recorded: \(cases: error)")
            if choices == made {
                pending = recorded
            }
            return .notRecorded(error)
        }
        recorded = choice
        apply(choice)
        return .recorded
    }

    /// Records the user's status message (`status_msg`, 3.24.2's Status field) in a command that keeps the presence
    /// the outbox holds when it is imported, after the setting's earlier commands; an empty message clears it.
    package func setStatus(_ text: String) async -> PresenceChoiceOutcome {
        let status: PresenceStatusChoice
        if text.isEmpty {
            status = .cleared
        } else {
            do throws(PresenceStatusTextError) {
                status = .message(try PresenceStatusText(text))
            } catch {
                return .invalidStatus
            }
        }
        await takeTurn()
        defer { endTurn() }
        do throws(CommandSubmitFailure) {
            try await submit(SetPresenceCommand(keepingPresence: status))
        } catch {
            Log.ui.error("the status message could not be recorded: \(cases: error)")
            return .notRecorded(error)
        }
        pendingStatus = text
        markStatusUnread(false)
        applyStatus(text)
        return .recorded
    }

    /// Submits `payload` while holding the turn, and raises the revision the setting waits for by the one its import
    /// adds: one past the stored revision, or past the revision earlier recorded commands will reach.
    private func submit(_ payload: SetPresenceCommand) async throws(CommandSubmitFailure) {
        let revision: OutboxRevision
        do throws(StoreFailure) {
            revision = try await readers.read { snapshot throws(StoreFailure) in try PresenceOutbox.revision(in: snapshot) }.value
        } catch {
            throw .storage(error)
        }
        _ = try await commands.submit(try Self.command(payload))
        awaited = OutboxRevision(max(awaited?.value ?? 0, revision.value) + 1)
    }

    /// Waits until none of the setting's earlier commands is being submitted, then takes the turn: the commands reach
    /// the inbox in the order the user made them.
    private func takeTurn() async {
        guard submitting else {
            submitting = true
            return
        }
        await TrackedContinuation.wait { (turn: TrackedResumer<Void, Never>) in turns.append(turn) }
    }

    /// Hands the turn to the oldest waiting submission, or frees it.
    private func endTurn() {
        guard !turns.isEmpty else {
            submitting = false
            return
        }
        _ = turns.removeFirst().resume(returning: ())
    }

    /// The presence a choice of the checkbox submits.
    private static func presence(of choice: OnlineVisibility) -> OwnPresence {
        choice == .hidden ? .offline : .online
    }

    /// Reads the stored choice. Once no command is being submitted and the row has reached the revision of the
    /// setting's last recorded command, the stored choice and message are the user's: what the setting kept gives way.
    private func read() async {
        do {
            let (chosen, message, revision) = try await readers.read { snapshot throws(StoreFailure) in
                (try PresenceOutbox.chosen(in: snapshot), try PresenceOutbox.statusMessage(in: snapshot), try PresenceOutbox.revision(in: snapshot))
            }.value
            await choiceRead()
            statistics.reads += 1
            stored = chosen == .offline ? .hidden : .shown
            if !submitting, awaited.map({ revision >= $0 }) ?? true {
                awaited = nil
                recorded = nil
                pending = nil
                pendingStatus = nil
            }
            if message != outboxMessage {
                /* The outbox's first read gives way to a report the server already made; a later change of the outbox
                   (a status recorded here) is the newest. */
                if outboxMessage != nil || latestMessage == nil {
                    latestMessage = message
                }
                outboxMessage = message
            }
            applyStatus(pendingStatus ?? latestMessage ?? message)
            apply(pending ?? stored)
        } catch {
            Log.ui.error("the presence choice could not be read: \(cases: error)")
            statistics.reads += 1
            apply(.unreadable)
        }
    }

    /// Shows `message`, telling the field when it changed.
    private func applyStatus(_ message: String) {
        guard message != statusMessage else {
            return
        }
        statusMessage = message
        changed()
    }

    /// Shows `visibility`, telling the checkbox when it changed.
    private func apply(_ visibility: OnlineVisibility) {
        guard visibility != choice else {
            return
        }
        if choice != .notRead {
            choiceRevision += 1
        }
        choice = visibility
        changed()
    }

    /// The command of `payload` from the interface.
    private static func command(_ payload: SetPresenceCommand) throws(CommandSubmitFailure) -> Command {
        do {
            return try Command(payload, lane: .independent, origin: .ui)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(SetPresenceCommand.kind) declares invalid payload versions")))
        }
    }
}

/// The server's reports of an account's own presence that the Status field shows: the account's user, the reports
/// (`m.presence` from sync and on-demand reads, the window's `AccountEphemeral`), and the on-demand read of it.
package struct OwnPresenceReports: Sendable {
    /// The account's own user.
    package let user: UserId
    /// The reports.
    package let ephemeral: any EphemeralReading
    /// Asks the server for the account's own presence once (`GET /presence/{userId}/status`), joining a read under way
    /// or asking anew: how the read ended.
    package let refresh: @Sendable (PresenceReadJoining) async -> AccountPresenceRead
    /// Whether this session's sync engine has applied a response (the account's stream reads `live`).
    package let synced: @Sendable () -> Bool
    /// Wakeups after each change of the account's stream standing.
    package let syncChanges: @Sendable () -> TrackedStream<Void>

    /// A stream of no changes, finished at once.
    package static let noSyncChanges: @Sendable () -> TrackedStream<Void> = {
        /// The stream and its continuation, finished before it is read.
        let changes = TrackedStream<Void>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }

    /// Reports of `user` in `ephemeral`, refreshed by `refresh`, judged against the session's sync as `synced` and
    /// `syncChanges` give it (never synced unless given).
    package init(
        user: UserId, ephemeral: any EphemeralReading, synced: @escaping @Sendable () -> Bool = { false },
        syncChanges: @escaping @Sendable () -> TrackedStream<Void> = OwnPresenceReports.noSyncChanges,
        refresh: @escaping @Sendable (PresenceReadJoining) async -> AccountPresenceRead
    ) {
        self.user = user
        self.ephemeral = ephemeral
        self.synced = synced
        self.syncChanges = syncChanges
        self.refresh = refresh
    }
}

/// Whether the user is shown online, as the setting reads it.
package enum OnlineVisibility: Sendable, Equatable {
    /// Not read yet.
    case notRead
    /// Shown online (the stored choice is `online` or `unavailable`, or the user never chose).
    case shown
    /// Shown offline (`offline`).
    case hidden
    /// The account's store could not be read.
    case unreadable
    /// The account's server has presence switched off (`ServerPresence.switchedOff`): nothing to show or choose.
    case notKeptByServer
}

/// What the account's server does with presence, as the app judges it from the server's answers.
package enum ServerPresence: Sendable, Equatable {
    /// Not judged yet: the controls show, as for a server that keeps presence.
    case unknown
    /// The server keeps presence: someone was reported online or away, or the own presence read back so.
    case kept
    /// The server has presence switched off, for this reason.
    case switchedOff(PresenceSwitchedOff)
}

/// How the app learnt that the server has presence switched off.
package enum PresenceSwitchedOff: Sendable, Equatable {
    /// The server refused the account's own presence read (`M_FORBIDDEN`).
    case refused
    /// The server answered the account's own presence `offline` after a `/sync` of this session asked to be online or
    /// away.
    case readBackOffline
}

/// How recording the user's presence choice ended.
package enum PresenceChoiceOutcome: Sendable, Equatable {
    /// The command is in the account's inbox; the owner imports it.
    case recorded
    /// It could not be recorded; nothing changed.
    case notRecorded(CommandSubmitFailure)
    /// The status message is longer than a status may be; nothing was recorded.
    case invalidStatus
}

/// Counts of one account's presence setting.
package struct PresenceSettingStatistics: Sendable, Equatable {
    /// Times a follower started its subscriptions.
    package var followerStarts = 0
    /// One-shot probes started by opening Settings on this account.
    package var settingsRechecks = 0
    /// Reads of the stored choice that ended.
    package var reads = 0
}
