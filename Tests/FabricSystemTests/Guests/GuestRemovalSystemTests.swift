import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Removing a guest across processes (EI 1.11, 1.36; ES 1.4.7; PLAN W12.4): through `GuestRemoval`, the production entry
/// the Accounts pane's model calls, reached by an app host's `removeAccount` line, while an upgrade is unresolved, after
/// one completed on another device, and with the app killed between the wipe and the leaves. tuwunel with the proxy's
/// `guest_strict` rule and upgrade emulation, and a nio peer whose user owns the rooms and reads the guest's membership.
/// Each case runs plain and under the `spec-minimum` and `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestRemovalSystemTests {
    /// While an attempt runs, removal is unavailable. When the proxy performs the emulated upgrade but drops its answer
    /// and answers the guest's next `whoami` with 500, the attempt ends with its `requested` row and the account `active`;
    /// the confirmation is the interrupted-upgrade one (no "Leave conversations"), and confirming wipes the store with no
    /// leave and no `/logout`, while the guest stays joined in every room. On the other-device path, killed at
    /// `creation.afterCreationTransaction` and relaunched with `--runtime held` (no recovery or acquisition first), removal
    /// finishes the new device's creation instead: the new row `active`, the guest `retired(.replacedAtUpgrade)`, nothing
    /// wiped, no `stoppingOwners`. Killed at `creation.afterBinding`, removal undoes the new device (row, item and store
    /// files gone) and enters `stoppingOwners` with no `pending_guest_leave` row. Killed after the creation transaction
    /// with the new store unreadable, removal leaves the new row `creating` and its store untouched and wipes the guest
    /// with no leave; the next launch, the store readable again, makes the new row `active` alone. After a completed
    /// `upgradedOnNewDevice`, the old guest session's confirmation is its own (no checkbox), and removing it leaves the
    /// new account's `active` row untouched and sends no leave and no `/logout`. No run leaves a `creating` row.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(25)), arguments: SalvageProfile.allCases)
    func removingAGuestWhileItsUpgradeIsUnresolvedLeavesNoRoom(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let nio = try await guests.scenario.peer("roomowner")

            // Act
            let interrupted = try await InterruptedRemoval.run(in: guests, rooms: nio.account)
            let finishing = try await HalfUpgradeRemoval.run(at: "creation.afterCreationTransaction", blocking: false, index: 1, in: guests)
            let undoing = try await HalfUpgradeRemoval.run(at: "creation.afterBinding", blocking: false, index: 2, in: guests)
            let unreadable = try await HalfUpgradeRemoval.run(at: "creation.afterCreationTransaction", blocking: true, index: 3, in: guests)
            let oldSession = try await OldSessionRemoval.run(in: guests, rooms: nio.account)

            // Assert
            #expect(interrupted.whileAttempting == ["unavailable", "unavailable"])
            #expect(interrupted.attemptOutcome.hasPrefix("failed"), "\(interrupted.attemptOutcome)")
            #expect(interrupted.journalAfterAttempt == "requested")
            #expect(interrupted.stageAfterAttempt == .active)
            #expect(interrupted.confirmation == "interruptedUpgrade")
            #expect(interrupted.removal.hasPrefix("removalStarted"), "\(interrupted.removal)")
            #expect(interrupted.storeGone)
            #expect(interrupted.leaves == 0)
            #expect(interrupted.logouts == 0)
            #expect(interrupted.memberships == ["join", "join"])
            #expect(finishing.removal.hasPrefix("upgradeFinished"), "\(finishing.removal)")
            #expect(finishing.replacingStage == .active)
            #expect(finishing.guestStage == .replacedAtUpgrade)
            #expect(finishing.guestFilesKept)
            #expect(!finishing.guestStoppedOwners)
            #expect(undoing.removal.hasPrefix("removalStarted"), "\(undoing.removal)")
            #expect(undoing.replacingStage == nil)
            #expect(!undoing.replacingItem)
            #expect(!undoing.replacingFiles)
            #expect(undoing.guestStage == RegistryStage(code: 5, detail: "05"))
            #expect(undoing.pendingLeaves == 0)
            #expect(unreadable.removal.hasPrefix("removalStarted"), "\(unreadable.removal)")
            #expect(unreadable.replacingStageWhileBlocked.map(RegistryStage.isCreating) == true)
            #expect(unreadable.digestsWhileBlocked == unreadable.digestsBefore)
            #expect(!unreadable.digestsBefore.isEmpty)
            #expect(unreadable.guestGoneWhileBlocked)
            #expect(unreadable.leaves == 0)
            #expect(unreadable.replacingStage == .active)
            #expect(unreadable.guestStage == nil)
            #expect(oldSession.confirmation.hasPrefix("oldSession"), "\(oldSession.confirmation)")
            #expect(oldSession.removal.hasPrefix("removalStarted"), "\(oldSession.removal)")
            #expect(oldSession.replacingBefore == oldSession.replacingAfter)
            #expect(oldSession.replacingAfter?.stage == .active)
            #expect(oldSession.leaves == 0)
            #expect(oldSession.logouts == 0)
            for creating in [finishing.creatingLeft, undoing.creatingLeft, unreadable.creatingLeft, oldSession.creatingLeft] {
                #expect(creating.isEmpty, "a creating row was left: \(creating)")
            }
        }
    }

    /// With "Leave conversations" on, a guest's removal killed after the wipe (`logout.afterSealingKeyDeleted`, before its
    /// server step) has sent no leave; the next launch of `role` alone resumes the journal: the proxy log holds one leave
    /// per room the store held (two joined, one invite declined) and no `/logout`, the room owner reads the guest's
    /// membership as `leave` in each, and the registry row goes.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: [HostRoleArgument.app, .agent], SalvageProfile.allCases)
    func aKillBetweenTheWipeAndTheLeavesResumesThemAtTheNextLaunchOfEitherRole(_ role: HostRoleArgument, _ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let nio = try await guests.scenario.peer("roomowner")
            let app = try await guests.scenario.launch(.app)
            let guest = try await guests.signInGuest(through: app)
            let joined = [try await guests.guestRoom(by: nio.account), try await guests.guestRoom(by: nio.account)]
            try await guests.join(guest, to: joined, through: app, seenBy: nio.account)
            let invited = try await guests.guestRoom(by: nio.account, invite: [guest.user.userID])
            try await guests.waitUntilHeld(joined + [invited], of: guest, through: app)
            let mark = try await guests.scenario.proxy.logMark()

            // Act
            try await app.arm("logout.afterSealingKeyDeleted")
            let removal = Task { try await app.removeAccount(guest.key, leaveConversations: true) }
            let killed = try await app.waitForCrashPoint(timeout: .seconds(120))
            _ = await removal.result
            let leavesBeforeResume = try await guests.requests(of: guest, endingWith: "/leave", since: mark).count
            let wiped = !FileManager.default.fileExists(atPath: guests.directory(of: guest.key).path(percentEncoded: false))
            let resumed = try await guests.scenario.launch(role)
            try await eventually("the removed guest's row goes", timeout: .seconds(120), interval: .milliseconds(200)) {
                try guests.row(of: guest.key) == nil
            }
            let leaves = try await guests.requests(of: guest, endingWith: "/leave", since: mark)
            let logouts = try await guests.logouts(since: mark)
            var memberships: [String] = []
            for room in joined + [invited] {
                memberships.append(try await guests.membership(of: guest.user.userID, in: room, as: nio.account))
            }
            try await resumed.quit()

            // Assert
            #expect(killed)
            #expect(leavesBeforeResume == 0)
            #expect(wiped)
            #expect(Set(leaves.compactMap { $0.path.removingPercentEncoding }) == Set((joined + [invited]).map { "/_matrix/client/v3/rooms/\($0.rawValue)/leave" }))
            #expect(leaves.count == 3)
            #expect(logouts.isEmpty)
            #expect(memberships == ["leave", "leave", "leave"])
        }
    }
}

/// The interrupted-upgrade part: an attempt held at its `/register`, then one whose answer is dropped.
private struct InterruptedRemoval {
    /// The confirmation and the removal while the attempt ran.
    let whileAttempting: [String]
    /// The attempt's outcome.
    let attemptOutcome: String
    /// The journal after the attempt.
    let journalAfterAttempt: String
    /// The stage after the attempt.
    let stageAfterAttempt: RegistryStage?
    /// The confirmation afterwards.
    let confirmation: String
    /// The removal's outcome.
    let removal: String
    /// Whether the store went.
    let storeGone: Bool
    /// The guest's leaves.
    let leaves: Int
    /// `/logout` requests.
    let logouts: Int
    /// The guest's membership in its rooms afterwards, read by the room owner.
    let memberships: [String]

    /// Runs the part on a Mac of its own, with rooms `owner` makes.
    static func run(in guests: GuestSystem, rooms owner: TestAccount) async throws -> InterruptedRemoval {
        let scenario = guests.scenario
        let mac = try scenario.anotherMac(named: "interrupted")
        let app = try await scenario.launch(.app, on: mac)
        let guest = try await guests.signInGuest(through: app, on: mac)
        let rooms = [try await guests.guestRoom(by: owner), try await guests.guestRoom(by: owner)]
        try await guests.join(guest, to: rooms, through: app, seenBy: owner)
        try await guests.waitUntilHeld(rooms, of: guest, through: app)
        try await guests.emulate(.inPlace, oldToken: .kept)
        let proxy = scenario.proxy
        try await proxy.addRule(.exactPath("/_matrix/client/v3/register", method: .post), .hold(name: "challenge", until: .release), times: 1)
        let attempt = Task { try await guests.upgrade(guest, through: app) }
        try await eventually("the proxy holds the upgrade's first /register", timeout: .seconds(60), interval: .milliseconds(50)) {
            try await proxy.pending().holds.contains("challenge")
        }
        let confirmationWhileAttempting = try await app.removalConfirmation(of: guest.key)
        let removalWhileAttempting = try await app.removeAccount(guest.key, leaveConversations: true)
        try await proxy.addRule(.exactPath("/_matrix/client/v3/register", method: .post), .dropAfterForward, times: 1)
        try await proxy.addRule(
            ProxyMatch(path: "/account/whoami$", token: guest.user.accessToken),
            .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN", "error": "server_error"])), forward: .never), times: 1)
        try await proxy.release(name: "challenge")
        let outcome = try await attempt.value
        let journal = try await app.guestState(of: guest.key).journal
        let stage = try guests.row(of: guest.key, on: mac)?.stage
        let mark = try await proxy.logMark()
        let confirmation = try await app.removalConfirmation(of: guest.key)
        let removal = try await app.removeAccount(guest.key, leaveConversations: true)
        try await eventually("the removed guest's row goes", timeout: .seconds(90), interval: .milliseconds(200)) {
            try guests.row(of: guest.key, on: mac) == nil
        }
        let storeGone = !FileManager.default.fileExists(atPath: guests.directory(of: guest.key, on: mac).path(percentEncoded: false))
        let leaves = try await guests.requests(of: guest, endingWith: "/leave", since: mark).count
        let logouts = try await guests.logouts(since: mark).count
        var memberships: [String] = []
        for room in rooms {
            memberships.append(try await guests.membership(of: guest.user.userID, in: room, as: owner))
        }
        try await app.quit()
        try await guests.scenario.proxy.stopEmulatingGuestUpgrade()
        return InterruptedRemoval(
            whileAttempting: [confirmationWhileAttempting, removalWhileAttempting], attemptOutcome: outcome, journalAfterAttempt: journal,
            stageAfterAttempt: stage, confirmation: confirmation, removal: removal, storeGone: storeGone, leaves: leaves,
            logouts: logouts, memberships: memberships)
    }
}

/// A removal after an other-device upgrade killed in its creation, run in an app relaunched with `--runtime held`.
private struct HalfUpgradeRemoval {
    /// The removal's outcome.
    let removal: String
    /// The new device's stage at the end, `nil` without a row.
    let replacingStage: RegistryStage?
    /// The new device's stage while its store was unreadable.
    let replacingStageWhileBlocked: RegistryStage?
    /// Whether the new device's item is still there.
    let replacingItem: Bool
    /// Whether the new device's directory is still there.
    let replacingFiles: Bool
    /// The guest's stage once the removal settled, `nil` without a row.
    let guestStage: RegistryStage?
    /// Whether the guest's store files are still there.
    let guestFilesKept: Bool
    /// Whether the guest was ever seen `loggingOut`.
    let guestStoppedOwners: Bool
    /// Whether the guest's row went while the new store was unreadable.
    let guestGoneWhileBlocked: Bool
    /// The guest's `pending_guest_leave` rows.
    let pendingLeaves: Int
    /// The new store's digests before the block and while blocked.
    let digestsBefore: [String: [UInt8]]
    /// The new store's digests after the removal ran with it blocked.
    let digestsWhileBlocked: [String: [UInt8]]
    /// The guest's leaves.
    let leaves: Int
    /// `creating` rows at the end.
    let creatingLeft: [String]

    /// Runs the part: a guest upgraded on another device, the app killed at `point`, the new store blocked when asked,
    /// removal in a held relaunch.
    static func run(at point: String, blocking: Bool, index: Int, in guests: GuestSystem) async throws -> HalfUpgradeRemoval {
        let scenario = guests.scenario
        let mac = try scenario.anotherMac(named: "half-\(index)")
        let watch = RegistryWatch(guests, on: mac)
        let app = try await scenario.launch(.app, on: mac)
        let guest = try await guests.signInGuest(through: app, on: mac)
        try await guests.emulate(.anotherDevice, oldToken: .kept)
        try await guests.killUpgrade(guest, through: app, at: point)
        guard let replacing = try guests.registry(on: mac).first(where: { $0.replaces == guest.key })?.account else {
            throw HarnessFailure.malformed(what: "the new device's row", reason: "none after \(point)")
        }
        let store = guests.directory(of: replacing, on: mac)
        let digestsBefore = try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: store)
        let storeFile = store.appending(path: "store.sqlite", directoryHint: .notDirectory).path(percentEncoded: false)
        if blocking {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: storeFile)
        }
        let mark = try await scenario.proxy.logMark()
        let held = try await scenario.launch(.app, on: mac, arguments: ["--runtime", "held"])
        let removal = try await held.removeAccount(guest.key, leaveConversations: true)
        let replacingWhileBlocked = try guests.row(of: replacing, on: mac)?.stage
        var guestGoneWhileBlocked = false
        if blocking {
            try await held.command("start")
            try await eventually("the guest's row goes", timeout: .seconds(90), interval: .milliseconds(200)) {
                try guests.row(of: guest.key, on: mac) == nil
            }
            guestGoneWhileBlocked = true
        }
        let guestRow = try guests.row(of: guest.key, on: mac)
        let pendingLeaves = try guests.pendingLeaves(of: guest.key, on: mac)
        let leaves = try await guests.requests(of: guest, endingWith: "/leave", since: mark).count
        try await held.quit()
        var digestsWhileBlocked: [String: [UInt8]] = [:]
        if blocking {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeFile)
            digestsWhileBlocked = try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: store)
            let next = try await scenario.launch(.app, on: mac)
            _ = try await next.creationRecovery(timeout: .seconds(90))
            try await next.waitForOwning(replacing, timeout: .seconds(90))
            try await next.quit()
        }
        let violations = await watch.stop()
        guard violations.isEmpty else {
            throw HarnessFailure.malformed(what: "the registry during \(point)", reason: "\(violations)")
        }
        let replacingRow = try guests.row(of: replacing, on: mac)
        return HalfUpgradeRemoval(
            removal: removal, replacingStage: replacingRow?.stage, replacingStageWhileBlocked: replacingWhileBlocked,
            replacingItem: try guests.hasItem(replacing, on: mac), replacingFiles: FileManager.default.fileExists(atPath: store.path(percentEncoded: false)),
            guestStage: blocking ? try guests.row(of: guest.key, on: mac)?.stage : guestRow?.stage,
            guestFilesKept: FileManager.default.fileExists(
                atPath: guests.directory(of: guest.key, on: mac).appending(path: "store.sqlite", directoryHint: .notDirectory).path(percentEncoded: false)),
            guestStoppedOwners: watch.loggingOutAccounts.contains(guest.key), guestGoneWhileBlocked: guestGoneWhileBlocked,
            pendingLeaves: pendingLeaves, digestsBefore: digestsBefore, digestsWhileBlocked: digestsWhileBlocked, leaves: leaves,
            creatingLeft: try guests.registry(on: mac).filter { RegistryStage.isCreating($0.stage) }.map(\.description))
    }
}

/// The removal of an old guest session after a completed `upgradedOnNewDevice`.
private struct OldSessionRemoval {
    /// The confirmation.
    let confirmation: String
    /// The removal's outcome.
    let removal: String
    /// The new account's row before and after.
    let replacingBefore: GuestRegistryRow?
    /// The new account's row after the removal settled.
    let replacingAfter: GuestRegistryRow?
    /// The guest's leaves.
    let leaves: Int
    /// `/logout` requests.
    let logouts: Int
    /// `creating` rows at the end.
    let creatingLeft: [String]

    /// Runs the part on a Mac of its own, with a room `owner` makes.
    static func run(in guests: GuestSystem, rooms owner: TestAccount) async throws -> OldSessionRemoval {
        let scenario = guests.scenario
        let mac = try scenario.anotherMac(named: "old-session")
        let app = try await scenario.launch(.app, on: mac)
        let guest = try await guests.signInGuest(through: app, on: mac)
        let room = try await guests.guestRoom(by: owner)
        try await guests.join(guest, to: [room], through: app, seenBy: owner)
        try await guests.emulate(.anotherDevice, oldToken: .kept)
        let outcome = try await guests.upgrade(guest, through: app)
        guard outcome == "upgradedOnNewDevice", let replacing = try guests.registry(on: mac).first(where: { $0.replaces == guest.key }) else {
            throw HarnessFailure.malformed(what: "the completed upgrade", reason: outcome)
        }
        let mark = try await scenario.proxy.logMark()
        let confirmation = try await app.removalConfirmation(of: guest.key)
        let removal = try await app.removeAccount(guest.key, leaveConversations: true)
        try await eventually("the old guest session's row goes", timeout: .seconds(90), interval: .milliseconds(200)) {
            try guests.row(of: guest.key, on: mac) == nil
        }
        let after = try guests.row(of: replacing.account, on: mac)
        let leaves = try await guests.requests(of: guest, endingWith: "/leave", since: mark).count
        let logouts = try await guests.logouts(since: mark).count
        try await app.quit()
        return OldSessionRemoval(
            confirmation: confirmation, removal: removal, replacingBefore: replacing, replacingAfter: after, leaves: leaves, logouts: logouts,
            creatingLeft: try guests.registry(on: mac).filter { RegistryStage.isCreating($0.stage) }.map(\.description))
    }
}
