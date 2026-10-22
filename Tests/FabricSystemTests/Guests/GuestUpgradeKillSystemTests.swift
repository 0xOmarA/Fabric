import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A guest's upgrade killed at every point of its journal (EI 1.36 "Recovery", EI 1.9; PLAN W12.4): an app host runs the
/// production `GuestUpgrade` through its `upgradeGuest` line with an agent host running beside it on the same Mac, and is
/// killed at one crash point; the agent owns the guest meanwhile, and the next app launch's `CreationRecovery` and journal
/// recovery decide. tuwunel cannot upgrade a guest (EI T7), so the proxy's upgrade emulation performs it (weaker oracle,
/// ES 4.2), and its `guest_strict` rule stays on throughout. Each case runs plain and under the `spec-minimum` and
/// `hostile` proxy profiles.
@Suite(.serialized, .scratchDirectory)
struct GuestUpgradeKillSystemTests {
    /// For every point of `run`'s path, a fresh Mac: a guest signs in, the app is killed at the point (or, for
    /// `creation.afterBinding=fail`, the creation fails once without a kill), and the app is launched again. Every run ends
    /// as `run` says: the unchanged guest, a member on the guest's own device (directly, or through "Finish creating your
    /// account" once the agent's `/sync` met the revoked token and made the guest `softLoggedOut(.upgradeInterrupted)`),
    /// or the new device `active` with the guest `retired(.replacedAtUpgrade)`, its sessions salvaged and `carryHeld`
    /// recorded once. No run leaves a `creating` row, two ownable rows of the user, a row whose access differs from its
    /// store's credentials, or a retired guest other than one replaced at the upgrade; a creating row the kill left is
    /// resolved by the relaunched app's launch recovery; and a new device that was undone is offered for removal in the
    /// member's sessions.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)), arguments: KillRun.allCases, SalvageProfile.allCases)
    func upgradeSurvivesAKillAtEveryJournalPoint(_ run: KillRun, _ profile: SalvageProfile) async throws {
        try await GuestSystem.with(profile) { guests in
            // Arrange
            let points = run.points

            // Act
            var rounds: [KillRound] = []
            for (index, point) in points.enumerated() {
                rounds.append(try await KillRound.run(point, of: run, index: index, in: guests))
            }

            // Assert
            #expect(rounds.count == points.count)
            for round in rounds {
                #expect(round.violations.isEmpty, "\(round.point.rule): \(round.violations)")
                #expect(round.creatingAtEnd.isEmpty, "\(round.point.rule) left \(round.creatingAtEnd)")
                #expect(round.mismatchedAccess.isEmpty, "\(round.point.rule): \(round.mismatchedAccess)")
                #expect(round.unexpectedlyRetired.isEmpty, "\(round.point.rule): \(round.unexpectedlyRetired)")
                #expect(round.end == round.point.end, "\(round.point.rule) ended \(round.end), not \(round.point.end)")
                #expect(round.resolvedAtLaunch == round.creatingAtKill, "\(round.point.rule): launch recovery \(round.resolvedAtLaunch), at the kill \(round.creatingAtKill)")
                #expect(round.interruptedBeforeFinish == round.point.end.needsFinish, "\(round.point.rule): interrupted \(round.interruptedBeforeFinish)")
                if round.point.end == .newDevice {
                    #expect(round.salvaged, "\(round.point.rule): the guest store was not salvaged")
                    #expect(round.carried == [round.guest.rawValue], "\(round.point.rule): carried \(round.carried)")
                }
                if round.point.end.isMember, run.answer == .anotherDevice {
                    #expect(round.undoneLeftovers.isEmpty, "\(round.point.rule): \(round.undoneLeftovers)")
                    #expect(round.otherDeviceOffered, "\(round.point.rule): the keyless new device is not offered for removal")
                }
            }
        }
    }
}

/// Which upgrade path a run kills, with which treatment of the guest's token.
enum KillRun: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// In place, the guest's token kept as the full user's.
    case inPlaceKept
    /// In place, the guest's token revoked at the answer.
    case inPlaceRevoked
    /// On another device, the guest's token kept.
    case anotherDeviceKept
    /// On another device, the guest's token revoked at the answer.
    case anotherDeviceRevoked

    /// The emulation's answer.
    var answer: GuestUpgradeAnswer {
        switch self {
        case .inPlaceKept, .inPlaceRevoked: .inPlace
        case .anotherDeviceKept, .anotherDeviceRevoked: .anotherDevice
        }
    }

    /// The emulation's treatment of the guest token.
    var oldToken: GuestOldToken {
        switch self {
        case .inPlaceKept, .anotherDeviceKept: .kept
        case .inPlaceRevoked, .anotherDeviceRevoked: .revokedAtAnswer
        }
    }

    /// The points of the path in production's order, each with the end it must reach (EI 1.36's recovery table).
    var points: [KillPoint] {
        let revoked = oldToken == .revokedAtAnswer
        let lostAnswer: UpgradeEnd = revoked ? .memberAfterFinish : .memberInPlace
        switch answer {
        case .inPlace:
            return [
                KillPoint(rule: "guestUpgrade.afterRequested", end: .unchangedGuest),
                KillPoint(rule: "guestUpgrade.afterAnswer", end: lostAnswer),
                KillPoint(rule: "guestUpgrade.afterCredentialsCommitted", end: .memberInPlace),
                KillPoint(rule: "guestUpgrade.afterAccessTransition", end: .memberInPlace),
            ]
        case .anotherDevice, .anotherUser, .stillGuest, .refused:
            return [
                "guestUpgrade.beforeAnsweredCommit", "guestUpgrade.afterAnsweredCommit", "creation.afterRow", "creation.afterKey",
                "creation.afterStoreFile", "creation.afterBinding",
            ].map { KillPoint(rule: $0, end: lostAnswer) } + [
                KillPoint(rule: "creation.afterCreationTransaction", end: .newDevice),
                KillPoint(rule: "guestUpgrade.afterJointTransition", end: .newDevice),
                KillPoint(rule: "creation.afterBinding=fail", end: lostAnswer),
            ]
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// One crash point of a run and the end it must reach.
struct KillPoint: Sendable, Equatable {
    /// The rule armed in the app (`name` kills, `name=fail` fails the step once without a kill).
    let rule: String
    /// The end.
    let end: UpgradeEnd

    /// Whether the rule kills the app.
    var kills: Bool {
        !rule.hasSuffix("=fail")
    }
}

/// Where an upgrade run ends.
enum UpgradeEnd: String, Sendable, Equatable {
    /// The guest as it was: access guest, `active`, no journal row.
    case unchangedGuest
    /// A member on the guest's own device, through the journal's recovery alone.
    case memberInPlace
    /// A member on the guest's own device, through "Finish creating your account" after `softLoggedOut(.upgradeInterrupted)`.
    case memberAfterFinish
    /// The new device's account `active` and the guest `retired(.replacedAtUpgrade)`.
    case newDevice
    /// Anything else (named in the round's readings).
    case other

    /// Whether the end is a member on the guest's device.
    var isMember: Bool {
        self == .memberInPlace || self == .memberAfterFinish
    }

    /// Whether the end goes through "Finish creating your account".
    var needsFinish: Bool {
        self == .memberAfterFinish
    }
}

/// What one killed attempt left and how the next launch resolved it.
struct KillRound: Sendable {
    /// The point.
    let point: KillPoint
    /// The guest's account.
    let guest: AccountKey
    /// Where the account ended.
    let end: UpgradeEnd
    /// Registry readings that broke EI 1.8's invariant.
    let violations: [String]
    /// Rows `creating` once the run settled.
    let creatingAtEnd: [String]
    /// Ownable rows whose registry access differs from their store's credentials.
    let mismatchedAccess: [String]
    /// Retired rows other than a guest replaced at the upgrade.
    let unexpectedlyRetired: [String]
    /// The rows `creating` right after the kill.
    let creatingAtKill: Set<AccountKey>
    /// The rows the relaunched app's launch recovery resolved.
    let resolvedAtLaunch: Set<AccountKey>
    /// Whether the guest was `softLoggedOut(.upgradeInterrupted)` before "Finish creating your account" ran.
    let interruptedBeforeFinish: Bool
    /// Whether the new store's salvage recorded the guest store `done`.
    let salvaged: Bool
    /// The sources the new store's `carryHeld` recorded.
    let carried: [String]
    /// Rows, items or store files of an undone new device that are still there.
    let undoneLeftovers: [String]
    /// Whether the member's sessions list another device the server lists (the keyless new device, offered for removal).
    let otherDeviceOffered: Bool

    /// Runs `point` of `run` on a Mac of its own.
    static func run(_ point: KillPoint, of run: KillRun, index: Int, in guests: GuestSystem) async throws -> KillRound {
        let scenario = guests.scenario
        let mac = try scenario.anotherMac(named: "kill-\(index)")
        let watch = RegistryWatch(guests, on: mac)
        let agent = try await scenario.launch(.agent, on: mac)
        let app = try await scenario.launch(.app, on: mac)
        let guest = try await guests.signInGuest(through: app, on: mac)
        try await guests.emulate(run.answer, oldToken: run.oldToken)
        try await app.arm(point.rule)
        var current = app
        var creatingAtKill: Set<AccountKey> = []
        var replacingAtKill: Set<AccountKey> = []
        var resolvedAtLaunch: Set<AccountKey> = []
        if point.kills {
            let attempt = Task { try await guests.upgrade(guest, through: app) }
            guard try await app.waitForCrashPoint(timeout: .seconds(120)) else {
                attempt.cancel()
                throw HarnessFailure.timedOut(what: "the upgrade to reach \(point.rule)")
            }
            _ = await attempt.result
            let rows = try guests.registry(on: mac)
            creatingAtKill = Set(rows.filter { RegistryStage.isCreating($0.stage) }.map(\.account))
            replacingAtKill = Set(rows.filter { $0.replaces == guest.key }.map(\.account))
        } else {
            _ = try await guests.upgrade(guest, through: app)
            replacingAtKill = Set(try guests.registry(on: mac).filter { $0.replaces == guest.key }.map(\.account))
        }
        var interrupted = false
        if point.end.needsFinish {
            try await guests.waitForStage(.upgradeInterrupted, of: guest.key, on: mac, timeout: .seconds(120))
            interrupted = true
        }
        if point.kills {
            current = try await scenario.launch(.app, on: mac)
            resolvedAtLaunch = Set(try await current.creationRecovery(timeout: .seconds(90)).map(\.account))
        }
        let end = try await settle(guest, expecting: point.end, through: current, on: mac, guests: guests)
        let rows = try guests.registry(on: mac)
        let mismatched = try await mismatches(rows, host: current)
        let replacing = rows.first { $0.replaces == guest.key && $0.stage == .active }
        var salvaged = false
        var carried: [String] = []
        if let replacing, end == .newDevice {
            salvaged = try await eventuallyFinds("the new store salvages the guest's", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await current.salvage(of: replacing.account).contains { $0.source == guest.key.rawValue && $0.state == "done" } ? true : nil
            }
            carried = try await eventuallyFinds("the new store carries the guest's held values", timeout: .seconds(120), interval: .milliseconds(200)) {
                let state = try await current.guestState(of: replacing.account)
                return state.carriedFrom.isEmpty ? nil : state.carriedFrom
            }
        }
        var leftovers: [String] = []
        var offered = false
        if end.isMember, run.answer == .anotherDevice {
            for account in replacingAtKill {
                if try guests.row(of: account, on: mac) != nil {
                    leftovers.append("row \(account.rawValue)")
                }
                if try guests.hasItem(account, on: mac) {
                    leftovers.append("item \(account.rawValue)")
                }
                if FileManager.default.fileExists(atPath: guests.directory(of: account, on: mac).path(percentEncoded: false)) {
                    leftovers.append("files \(account.rawValue)")
                }
            }
            if try guests.registry(on: mac).contains(where: { $0.replaces == guest.key }) {
                leftovers.append("a row replacing the guest")
            }
            offered = try await eventuallyFinds("the member's sessions list the new device", timeout: .seconds(60), interval: .milliseconds(300)) {
                try await current.sessionList(of: guest.key).contains { !$0.current && $0.serverListsIt } ? true : nil
            }
        }
        let violations = await watch.stop()
        let creatingAtEnd = try guests.registry(on: mac).filter { RegistryStage.isCreating($0.stage) }.map(\.description)
        let retired = rows.filter { row in
            row.stage.code == 4 && !(row.account == guest.key && row.stage == .replacedAtUpgrade && end == .newDevice)
        }.map(\.description)
        try await current.quit()
        try await agent.quit()
        return KillRound(
            point: point, guest: guest.key, end: end, violations: violations, creatingAtEnd: creatingAtEnd, mismatchedAccess: mismatched,
            unexpectedlyRetired: retired, creatingAtKill: creatingAtKill, resolvedAtLaunch: resolvedAtLaunch, interruptedBeforeFinish: interrupted,
            salvaged: salvaged, carried: carried, undoneLeftovers: leftovers, otherDeviceOffered: offered)
    }

    /// Waits until the guest reached `expected` (running "Finish creating your account" when it needs it); answers what it
    /// reached, `.other` when it reached something else within the time.
    private static func settle(
        _ guest: SystemGuest, expecting expected: UpgradeEnd, through app: SystemHost, on mac: TestMac, guests: GuestSystem
    ) async throws -> UpgradeEnd {
        switch expected {
        case .unchangedGuest:
            try await app.waitForOwning(guest.key, timeout: .seconds(90))
            let settled = try? await eventuallyFinds("the guest's journal is gone", timeout: .seconds(90), interval: .milliseconds(200)) { () async throws -> Bool? in
                let state = try await app.guestState(of: guest.key)
                let row = try guests.row(of: guest.key, on: mac)
                return state.journal == "none" && row?.stage == .active && row?.access == GuestRegistryRow.guest && state.access == GuestRegistryRow.guest
                    ? true : nil
            }
            return settled == true ? .unchangedGuest : .other
        case .memberInPlace, .memberAfterFinish:
            if expected == .memberAfterFinish {
                try await app.waitForOwning(guest.key, timeout: .seconds(90))
                let finished = try await guests.finish(guest, through: app)
                guard finished == "finished" else {
                    return .other
                }
            }
            let settled = try? await eventuallyFinds("the guest is a member on its device", timeout: .seconds(120), interval: .milliseconds(200)) { () async throws -> Bool? in
                guard let row = try guests.row(of: guest.key, on: mac), row.access == GuestRegistryRow.member, row.stage == .active,
                    row.device == guest.user.deviceID
                else {
                    return nil
                }
                let state = try await app.guestState(of: guest.key)
                return state.journal == "none" && state.access == GuestRegistryRow.member ? true : nil
            }
            return settled == true ? expected : .other
        case .newDevice:
            let settled = try? await eventuallyFinds("the new device replaced the guest", timeout: .seconds(120), interval: .milliseconds(200)) { () async throws -> GuestRegistryRow? in
                let rows = try guests.registry(on: mac)
                guard let replacing = rows.first(where: { $0.replaces == guest.key && $0.stage == .active }),
                    rows.first(where: { $0.account == guest.key })?.stage == .replacedAtUpgrade
                else {
                    return nil
                }
                return replacing
            }
            guard let replacing = settled else {
                return .other
            }
            try await app.waitForOwning(replacing.account, timeout: .seconds(90))
            return .newDevice
        case .other:
            return .other
        }
    }

    /// The ownable rows whose registry access differs from the access of their store's credentials.
    private static func mismatches(_ rows: [GuestRegistryRow], host: SystemHost) async throws -> [String] {
        var found: [String] = []
        for row in rows where row.isOwnable {
            let state = try await host.guestState(of: row.account)
            if state.access != row.access {
                found.append("\(row) with store access \(state.access)")
            }
        }
        return found
    }
}
