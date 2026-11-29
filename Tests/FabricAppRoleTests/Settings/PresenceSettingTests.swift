import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// "Show when I'm online" and the Status field share one command kind (`sync.setPresence`); a saved status carries no
/// presence, so the owner keeps whatever presence the user chose last, even while that choice is still in the inbox
/// (DESIGN 3.24.2). Over a real account store (the inbox double imports nothing; the tests write the rows the owner's
/// import would, through the feed the setting follows) and an inbox that holds one submission at a latch, so the order
/// of the steps fixes the overlap, never a sleep.
@MainActor
@Suite(.scratchDirectory)
struct PresenceSettingTests {
    /// Turning the checkbox off disables the Status field, which saves what was typed while the offline command is
    /// still being recorded: the status command carries no presence, not the stored `online`, so it does not turn
    /// presence back on, and the checkbox reads off.
    @Test func statusSavedWhilePresenceIsTurnedOffKeepsItOff() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let readers = try ReaderPool(
            store: StoreLocation(root: scene.paths, account: account), connections: ReaderCount(1), profile: .host,
            sealing: scene.custodian.sealingKey(for: account))
        let inbox = PresenceInbox(holding: 0)
        let presence = PresenceSetting(readers: readers, feed: Self.feed(in: scene), commands: inbox)
        let work = Activity.tracked()
        let turningOff: @MainActor () async -> PresenceChoiceOutcome = { await presence.setShowOnline(false) }
        let saving: @MainActor () async -> PresenceChoiceOutcome = { await presence.setStatus("In a meeting") }
        let turnOff = work.root("test.showOnline", operation: turningOff)
        await inbox.latch.untilHeld(atLeast: 1)

        // Act
        let save = work.root("test.status", operation: saving)
        await work.quiescent()
        inbox.latch.open()
        let turnedOff = await turnOff.value
        let saved = await save.value

        // Assert
        #expect(turnedOff == .recorded)
        #expect(saved == .recorded)
        #expect(inbox.sent.map(\.presence) == [.offline, nil])
        #expect(inbox.sent.map(\.status) == [.unchanged, .message(try PresenceStatusText("In a meeting"))])
        #expect(presence.showOnline == .hidden)
    }

    /// Turning the checkbox back on while a status is still being recorded: the setting submits its commands in the
    /// order the user made them, so the presence command comes last and the user ends up shown online, as the
    /// checkbox says.
    @Test func presenceTurnedOnWhileAStatusIsBeingSavedComesLast() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let readers = try ReaderPool(
            store: StoreLocation(root: scene.paths, account: account), connections: ReaderCount(1), profile: .host,
            sealing: scene.custodian.sealingKey(for: account))
        let inbox = PresenceInbox(holding: 1)
        let presence = PresenceSetting(readers: readers, feed: Self.feed(in: scene), commands: inbox)
        let work = Activity.tracked()
        let saving: @MainActor () async -> PresenceChoiceOutcome = { await presence.setStatus("In a meeting") }
        let turningOn: @MainActor () async -> PresenceChoiceOutcome = { await presence.setShowOnline(true) }
        _ = await presence.setShowOnline(false)
        let save = work.root("test.status", operation: saving)
        await inbox.latch.untilHeld(atLeast: 1)

        // Act
        let turnOn = work.root("test.showOnline", operation: turningOn)
        await work.quiescent()
        inbox.latch.open()
        let saved = await save.value
        let turnedOn = await turnOn.value

        // Assert
        #expect(saved == .recorded)
        #expect(turnedOn == .recorded)
        #expect(inbox.sent.map(\.presence) == [.offline, nil, .online])
        #expect(presence.showOnline == .shown)
    }
    /// The Status field's three outcomes (3.24.2 `statusFieldSendsStatusMessage`): a message is sent as it was typed,
    /// an empty field clears the message, and one longer than a status may be is refused with nothing recorded; none
    /// of them names a presence.
    @Test func statusFieldSendsStatusMessage() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let inbox = PresenceInbox(holding: -1)
        let setting = PresenceSetting(readers: try Self.readers(of: account, in: scene), feed: Self.feed(in: scene), commands: inbox)

        // Act
        let set = await setting.setStatus("In a meeting")
        let cleared = await setting.setStatus("")
        let tooLong = await setting.setStatus(String(repeating: "a", count: PresenceStatusText.maximumCharacters + 1))

        // Assert
        #expect(set == .recorded)
        #expect(cleared == .recorded)
        #expect(tooLong == .invalidStatus)
        #expect(inbox.sent.map(\.status) == [.message(try PresenceStatusText("In a meeting")), .cleared])
        #expect(inbox.sent.map(\.presence) == [nil, nil])
        #expect(setting.statusMessage == "")
    }

    /// A status set in another client (3.24.2): the server reports the account's own `status_msg`, which the Status
    /// field shows although Fabric never sent it, and a later commit that leaves the outbox as it was does not hide it;
    /// when the server reports another one, the field follows.
    @Test func statusSetInAnotherClientShows() async throws {
        // Arrange
        let scene = try AppScene()
        let session = try await scene.signIn()
        let account = session.key
        let user = session.userId
        let feed = Self.feed(in: scene)
        let reported = ReportedPresence()
        reported.report(status: "On a train", for: user, at: scene.time.timeSource.continuousNow)
        let reports = OwnPresenceReports(user: user, ephemeral: reported) { _ in .notOwnedHere }
        let presence = PresenceSetting(readers: try Self.readers(of: account, in: scene), feed: feed, commands: PresenceInbox(holding: -1), reports: reports)

        // Act
        presence.startFollowing()
        await scene.settle { presence.statistics.reads > 0 && presence.statusMessage != nil }
        let first = presence.statusMessage
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.acknowledge(OutboxRevision(0), in: &txn)
        }
        let afterCommit = presence.statusMessage
        reported.report(status: "Back at my desk", for: user, at: scene.time.timeSource.continuousNow)
        await scene.settle { presence.statusMessage == "Back at my desk" }
        let followed = presence.statusMessage

        // Assert
        #expect(first == "On a train")
        #expect(afterCommit == "On a train")
        #expect(followed == "Back at my desk")
    }

    /// N28L-34: the follower's first probe is asked before this process holds the account's lease, so it reads nothing;
    /// once the lease is up (a change of the account's stream standing), it is asked again and the person's status shows,
    /// before any sync. Fails if a probe that found no lease is not asked again until the first sync (the status then
    /// waits for it).
    @Test func aStartupProbeBeforeTheLeaseIsAskedAgainOnceTheLeaseIsUp() async throws {
        // Arrange
        let scene = try AppScene()
        let session = try await scene.signIn()
        let user = session.userId
        let reported = ReportedPresence()
        let owned = Mutex(false)
        let asked = Mutex(0)
        let streams = Mutex<[TrackedStream<Void>.Continuation]>([])
        let instant = scene.time.timeSource.continuousNow
        let reports = OwnPresenceReports(
            user: user, ephemeral: reported, synced: { false },
            syncChanges: {
                let pair = TrackedStream<Void>.makeStream()
                streams.withLock { $0.append(pair.continuation) }
                return pair.stream
            }
        ) { _ in
            asked.withLock { $0 += 1 }
            guard owned.withLock({ $0 }) else {
                return .notOwnedHere
            }
            reported.report(status: "Reading the release notes", for: user, at: instant)
            return .read(.merged)
        }
        let presence = PresenceSetting(
            readers: try Self.readers(of: session.key, in: scene), feed: Self.feed(in: scene), commands: PresenceInbox(holding: -1), reports: reports)
        presence.startFollowing()
        await scene.settle { asked.withLock { $0 } == 1 && streams.withLock { $0.count } == 1 }
        let beforeTheLease = presence.statusMessage

        // Act
        owned.withLock { $0 = true }
        streams.withLock { $0 }.forEach { $0.yield(()) }
        await scene.settle { presence.statusMessage == "Reading the release notes" }
        let shown = presence.statusMessage
        streams.withLock { $0 }.forEach { $0.finish() }

        // Assert
        #expect(beforeTheLease != "Reading the release notes", "the status showed before any read: \(String(describing: beforeTheLease))")
        #expect(shown == "Reading the release notes", "the status waited for the first sync: \(String(describing: shown))")
        #expect(asked.withLock { $0 } == 2)
    }

    /// Mistake: a status the server could not tell shown as an empty Status field (C-287): when the account's own
    /// presence read fails and no report, no status the person set and no status of the outbox gives it, the status is
    /// unread; a report of the account's status then ends that and shows it.
    @Test func aFailedOwnPresenceReadLeavesTheStatusUnread() async throws {
        // Arrange
        let scene = try AppScene()
        let session = try await scene.signIn()
        let user = session.userId
        let reported = ReportedPresence()
        let reports = OwnPresenceReports(user: user, ephemeral: reported, synced: { true }) { _ in .read(.unavailable) }
        let presence = PresenceSetting(
            readers: try Self.readers(of: session.key, in: scene), feed: Self.feed(in: scene), commands: PresenceInbox(holding: -1), reports: reports)

        // Act
        presence.startFollowing()
        await scene.settle { presence.statistics.reads > 0 && presence.statusUnread }
        let unread = presence.statusUnread
        reported.report(status: "On a train", for: user, at: scene.time.timeSource.continuousNow)
        await scene.settle { presence.statusMessage == "On a train" }

        // Assert
        #expect(unread, "a failed read left the status shown as \(String(describing: presence.statusMessage))")
        #expect(!presence.statusUnread)
        #expect(presence.statusMessage == "On a train")
    }

    /// "Show when I'm online" is off in the store and the session has synced; opening Settings asks the server for the
    /// account's own presence; while that read is in flight the person's "on" reaches the store (the owner imported it);
    /// the read answers offline, as it must for a hidden account. That answer is not judged "the server has presence off": the box stays, and presence is not
    /// hidden everywhere. Before, it was judged with the choice made after it was asked. Both reads of the start (the
    /// follower's own and the one after the session's first sync) are held at the server before the box is turned on.
    @Test
    func anOfflineReadAskedWhileHiddenIsNotJudgedAfterTheBoxIsTurnedOn() async throws {
        // Arrange
        let scene = try AppScene()
        let session = try await scene.signIn()
        let user = session.userId
        let latch = ClockFreeLatch()
        let offline = OfflinePresence(user: user, at: scene.time.timeSource.continuousNow)
        let reports = OwnPresenceReports(user: user, ephemeral: offline, synced: { true }) { _ in
            await latch.pass()
            return .read(.merged)
        }
        let feed = Self.feed(in: scene)
        try await Self.owner(of: session.key, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.offline, status: .unchanged, in: &txn)
        }
        let presence = PresenceSetting(
            readers: try Self.readers(of: session.key, in: scene), feed: feed, commands: PresenceInbox(holding: -1), reports: reports)
        presence.startFollowing()
        await latch.untilHeld(atLeast: 2)
        await scene.settle { presence.showOnline == .hidden }

        // Act
        try await Self.commit(to: presence, of: session.key, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.online, status: .unchanged, in: &txn)
        }
        latch.open()
        _ = await scene.rest()
        let judged = presence.serverPresence
        let shown = presence.showOnline

        // Assert
        #expect(judged != .switchedOff(.readBackOffline))
        #expect(shown == .shown, "the box reads \(shown), the server judged \(judged)")
    }

    /// The session has synced when the pane opens, so the server's presence is asked at once, while the stored choice
    /// (shown) is still being read; the server answers offline, as one with presence switched off does. Once the choice
    /// is read the answer is judged: the server has presence off. Before, a read asked before the choice was read counted
    /// as asked while hidden and was never judged, and Account Information rested with the server's presence unknown
    /// (`PresenceOffCapabilityTests` on Synapse).
    @Test func aReadAskedBeforeTheChoiceWasReadIsJudgedOnceItIsRead() async throws {
        // Arrange
        let scene = try AppScene()
        let session = try await scene.signIn()
        let user = session.userId
        let latch = ClockFreeLatch()
        let offline = OfflinePresence(user: user, at: scene.time.timeSource.continuousNow)
        let reports = OwnPresenceReports(user: user, ephemeral: offline, synced: { true }) { _ in
            await latch.pass()
            return .read(.merged)
        }
        let feed = Self.feed(in: scene)
        try await Self.owner(of: session.key, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.online, status: .unchanged, in: &txn)
        }
        let presence = PresenceSetting(
            readers: try Self.readers(of: session.key, in: scene), feed: feed, commands: PresenceInbox(holding: -1), reports: reports)
        let held = HeldFirstPass()
        presence.choiceRead = { await held.pass() }
        scene.waitEndedOnlyByTheTest(HeldGate.wait)
        presence.startFollowing()
        await latch.untilHeld(atLeast: 2)
        await scene.settle { held.gate.waiting == 1 }

        // Act
        held.gate.release()
        await scene.settle { presence.statistics.reads >= 1 }
        latch.open()
        _ = await scene.rest()
        let judged = presence.serverPresence

        // Assert
        #expect(judged == .switchedOff(.readBackOffline))
    }

    /// The store holds `offline`; the user turns presence on and off again before the owner imports either. A commit
    /// that leaves the row at offline must not end what the setting keeps: when the owner then imports the "on"
    /// command, the checkbox still reads off, and after the "off" one the stored choice shows.
    @Test func checkboxKeepsTheLastChoiceUntilEveryCommandIsImported() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let feed = Self.feed(in: scene)
        try await Self.owner(of: account, in: scene, feed: feed) { txn throws(StoreFailure) in try PresenceOutbox.desire(.offline, status: .unchanged, in: &txn) }
        let presence = PresenceSetting(readers: try Self.readers(of: account, in: scene), feed: feed, commands: PresenceInbox(holding: -1))
        presence.startFollowing()
        await scene.settle { presence.showOnline == .hidden }
        _ = await presence.setShowOnline(true)
        _ = await presence.setShowOnline(false)
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.acknowledge(OutboxRevision(1), in: &txn)
        }

        // Act
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.online, status: .unchanged, in: &txn)
        }
        let afterOn = presence.showOnline
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.offline, status: .unchanged, in: &txn)
        }
        let afterOff = presence.showOnline
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.online, status: .unchanged, in: &txn)
        }
        let afterElsewhere = presence.showOnline

        // Assert
        #expect(afterOn == .hidden)
        #expect(afterOff == .hidden)
        #expect(afterElsewhere == .shown)
    }

    /// The user turns presence off (recorded, not imported yet), then on again, and that command fails: the checkbox
    /// falls back to the recorded choice, off, while the store still holds the older `online`, and the stored choice
    /// shows once the owner imports the recorded command.
    @Test func failedChoiceGivesWayToTheLastRecordedOne() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let feed = Self.feed(in: scene)
        let inbox = PresenceInbox(holding: -1, failingFrom: 1)
        let presence = PresenceSetting(readers: try Self.readers(of: account, in: scene), feed: feed, commands: inbox)
        presence.startFollowing()
        await scene.settle { presence.showOnline == .shown }
        let off = await presence.setShowOnline(false)
        let on = await presence.setShowOnline(true)

        // Act
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.acknowledge(OutboxRevision(0), in: &txn)
        }
        let beforeImport = presence.showOnline
        try await Self.commit(to: presence, of: account, in: scene, feed: feed) { txn throws(StoreFailure) in
            try PresenceOutbox.desire(.offline, status: .unchanged, in: &txn)
        }
        let afterImport = presence.showOnline

        // Assert
        #expect(off == .recorded)
        #expect(on == .notRecorded(.diskFull))
        #expect(beforeImport == .hidden)
        #expect(afterImport == .hidden)
    }

    /// A feed whose subscribers count in the scene's census, over the scene's clock: the setting's follower is a tracked
    /// task of the scene, busy from a commit until its read of the store returns, so the scene does not come to rest
    /// while that read runs. A feed over a standalone census would leave the follower untracked.
    private static func feed(in scene: AppScene) -> ChangeFeed {
        ChangeFeed(census: scene.system.census)
    }

    /// A reader pool over `account`'s store.
    private static func readers(of account: AccountKey, in scene: AppScene) throws -> ReaderPool {
        try ReaderPool(
            store: StoreLocation(root: scene.paths, account: account), connections: ReaderCount(1), profile: .host,
            sealing: scene.custodian.sealingKey(for: account))
    }

    /// Writes `body` into `account`'s store as its owner's import would, publishing the commit on `feed`.
    private static func owner(
        of account: AccountKey, in scene: AppScene, feed: ChangeFeed, _ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void
    ) async throws {
        try await scene.writeAsOwner(of: account, projections: false, feed: feed, body)
    }

    /// Writes `body` as `owner` does and waits until `presence` has read the store after the commit.
    private static func commit(
        to presence: PresenceSetting, of account: AccountKey, in scene: AppScene, feed: ChangeFeed,
        _ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void
    ) async throws {
        let reads = presence.statistics.reads
        try await owner(of: account, in: scene, feed: feed, body)
        await scene.settle { presence.statistics.reads > reads }
    }
}

/// An inbox that records each presence command and holds the submission numbered `holding` (from 0) at a latch until
/// the test opens it; every other submission goes straight through. It imports nothing, so the store keeps its choice.
/// From submission `failingFrom` on, it records nothing and answers each with a full disk.
private final class PresenceInbox: CommandSubmitter {
    /// Where the held submission waits.
    let latch = ClockFreeLatch()
    /// The submission held.
    private let holding: Int
    /// The first submission that fails.
    private let failingFrom: Int
    /// Submissions so far.
    private let arrivals = Mutex(0)
    /// The commands recorded, in order.
    private let recorded = Mutex<[SetPresenceCommand]>([])

    /// An inbox holding submission `holding` and failing every submission from `failingFrom` on.
    init(holding: Int, failingFrom: Int = .max) {
        self.holding = holding
        self.failingFrom = failingFrom
    }

    /// The commands recorded so far.
    var sent: [SetPresenceCommand] {
        recorded.withLock { $0 }
    }

    /// Waits at the latch when this is the held submission, then records the command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        let number = arrivals.withLock { count in
            defer { count += 1 }
            return count
        }
        if number == holding {
            await latch.pass()
        }
        if number >= failingFrom {
            throw .diskFull
        }
        do {
            let payload = try SetPresenceCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
            recorded.withLock { $0.append(payload) }
        } catch {
            Issue.record("a command that is not a presence choice: \(command.kind)")
        }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }
}

/// The server's presence reports a test sets by hand, waking its observers as the account's relay does.
private final class ReportedPresence: EphemeralReading {
    /// The maps.
    private let maps = Mutex(EphemeralMaps())
    /// The observers.
    private let wakes = EphemeralWakes()

    /// The maps now.
    func snapshot() -> EphemeralMaps {
        maps.withLock { $0 }
    }

    /// A stream of the caller's own.
    func changes() -> TrackedStream<Void> {
        wakes.subscribe()
    }

    /// Records a report of `user` online with `status`, received at `received`, as an `m.presence` from sync does, and
    /// wakes the observers.
    func report(status: String, for user: UserId, at received: ContinuousClock.Instant) {
        maps.withLock { maps in
            maps.presence[user] = PresenceReport(
                state: "online", currentlyActive: true, lastActive: .notReported, statusMessage: status, displayName: nil, avatarURL: nil,
                received: received)
            maps.revision += 1
        }
        wakes.publish()
    }
}

/// The server's report of the account's own presence as offline, received at `received`, with no observers to wake.
private final class OfflinePresence: EphemeralReading {
    /// The maps.
    private let maps: EphemeralMaps
    /// The observers.
    private let wakes = EphemeralWakes()

    /// `user` reported offline at `received`.
    init(user: UserId, at received: ContinuousClock.Instant) {
        var maps = EphemeralMaps()
        maps.presence[user] = PresenceReport(
            state: "offline", currentlyActive: false, lastActive: .notReported, statusMessage: nil, displayName: nil, avatarURL: nil,
            received: received)
        maps.revision += 1
        self.maps = maps
    }

    /// The maps.
    func snapshot() -> EphemeralMaps {
        maps
    }

    /// A stream of the caller's own.
    func changes() -> TrackedStream<Void> {
        wakes.subscribe()
    }
}
