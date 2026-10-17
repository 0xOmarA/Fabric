import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The salvage of retired stores and the offer of their old sessions (EI 1.11, 1.12; PLAN W12.5), through FabricHost's
/// `signIn` line over the production sign-in model, tuwunel and nio (strong oracle: nio wrote every text, Fabric must
/// decrypt each from a session it only had in the retired store). W13.1 does not depend on W12.5, so each test runs
/// under the plain proxy and under the `spec-minimum` and `hostile` profiles too.
@Suite(.serialized, .scratchDirectory)
struct RetiredSalvageSystemTests {
    /// Member A decrypts 600 of nio's messages, each in a Megolm session of its own (more than one 500-session chunk);
    /// another session of A deletes A's Fabric device, A's next request meets `M_UNKNOWN_TOKEN` and `whoami` 401, and A
    /// is `retired(.deviceRevoked)`. "Sign in again" through the `signIn` line creates a new device and store, whose
    /// salvage is killed at its second commit (`salvage.beforeCommit(2)`); the relaunch resumes from the cursor, records
    /// the source `done` with every session the retired store holds merged once (nio's 600, and A's own outbound session
    /// when its send after the revocation got that far before the `401`), every session stored with provenance `imported(.retiredStore)` and
    /// no backup generation; the new store's back-pagination places the old events and each decrypts to nio's text; the
    /// retired store's bytes never changed after its owner yielded. `retiredSessionsOffered` waits with the old device,
    /// the sessions list shows it as an old session of this Mac, and its removal (tuwunel answers 200 after the password
    /// stage for a device it already deleted) followed by `answerOldSessions` records the item `done`, so the next launch
    /// offers nothing and runs no salvage chunk; the first device, with no retired store to offer, had the item done at
    /// once, which only the composed driver records.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)), arguments: SalvageProfile.allCases)
    func aRevokedDeviceSignsInAgainAndSalvagesItsHistory(_ profile: SalvageProfile) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let rig = SalvageRig(scenario: scenario)
            let user = try await scenario.instance.registerUser(prefix: "salv")
            let first = try await scenario.launch(.app)
            let old = try await first.signIn(user, homeserver: scenario.homeserver)
            let oldDevice = try rig.device(of: old)
            try await first.waitForOwning(old, timeout: .seconds(90))
            try await rig.waitForDeviceKeys(of: user, device: oldDevice)
            let firstOffer = try await eventuallyFinds("the first device's checklist is evaluated", timeout: .seconds(60), interval: .milliseconds(100)) {
                try await first.bootstrapState("retiredSessionsOffered", of: old)
            }
            let nio = try await scenario.peer("salvnio")
            let room = try await nio.createRoom(name: "Salvaged", encryption: .encrypted, invite: [user.userID])
            try await scenario.join(room, user: user)
            try await nio.syncOnce()
            var texts: [EventId: String] = [:]
            for index in 0..<600 {
                let text = "salvaged \(index)"
                texts[try await nio.sendText(text, to: room)] = text
                _ = try await nio.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            }
            try await eventually("the old store holds every session", timeout: .seconds(300), interval: .milliseconds(500)) {
                try await first.sessions(of: old).count >= 600
            }
            try await rig.revoke(oldDevice, of: user)
            try await first.submitText("after the revocation", to: room, account: old)
            try await eventually("the old account is retired deviceRevoked", timeout: .seconds(120), interval: .milliseconds(200)) {
                try rig.stage(of: old)?.hasPrefix("4 03") == true
            }
            try await first.waitForLeaseEnd(of: old, timeout: .seconds(90))
            let digestsBefore = try rig.storeDigests(of: old)
            let retiredSessions = try await first.sessions(of: old).count
            try await first.command("crashAt", ["rule": "salvage.beforeCommit(2)=terminate"])

            // Act
            let new = try await first.signIn(user, homeserver: scenario.homeserver)
            let killed = try await first.waitForCrashPoint(timeout: .seconds(180))
            let second = try await scenario.launch(.app)
            try await second.waitForOwning(new, timeout: .seconds(90))
            let salvaged = try await eventuallyFinds("the salvage finishes", timeout: .seconds(180), interval: .milliseconds(200)) {
                try await second.salvage(of: new).first { $0.state == "done" }
            }
            let sessions = try await second.sessions(of: new)
            let states = try await second.paginate(room, of: new, until: Array(texts.keys))
            let digestsAfter = try rig.storeDigests(of: old)
            let offeredBefore = try await second.bootstrapState("retiredSessionsOffered", of: new)
            let listing = try await second.sessionList(of: new)
            let removal = try await second.command(
                "signOutSessions", ["account": .string(new.rawValue), "devices": [.string(oldDevice.rawValue)], "password": .string(user.password)],
                timeout: .seconds(120))
            try await second.command("answerOldSessions", ["account": .string(new.rawValue), "answer": "removed"])
            let offeredAfter = try await eventuallyFinds("the offer is answered", timeout: .seconds(60), interval: .milliseconds(100)) {
                try await second.bootstrapState("retiredSessionsOffered", of: new).flatMap { $0 == "done" ? $0 : nil }
            }
            try await second.quit()
            let third = try await scenario.launch(.app, crashPoints: try CrashPoints.parse("salvage.beforeCommit(*)=terminate"))
            try await third.waitForOwning(new, timeout: .seconds(90))
            let listingAfter = try await third.sessionList(of: new)
            let mark = try await third.syncToken(of: new)
            _ = try await nio.sendText("after the salvage", to: room)
            try await eventually("the relaunched owner commits a sync", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await third.syncToken(of: new) != mark
            }
            let salvageAfterRelaunch = try await third.salvage(of: new)

            // Assert
            #expect(firstOffer == "done")
            #expect(killed)
            #expect(salvaged.source == old.rawValue)
            #expect(retiredSessions >= 600)
            #expect(salvaged.merged == Int64(retiredSessions))
            #expect(sessions.count == retiredSessions)
            #expect(sessions.allSatisfy { $0.provenance.contains("retiredStore") && !$0.backedUp })
            #expect(states.count == 600)
            for state in states {
                #expect(state.placements > 0, "\(state.event) is not placed")
                #expect(state.body == texts[try EventId(state.event)], "\(state.event) decrypts to \(String(describing: state.body))")
            }
            #expect(!digestsBefore.isEmpty)
            #expect(digestsAfter == digestsBefore)
            #expect(offeredBefore == "pending")
            #expect(listing.contains(SessionListing(device: oldDevice.rawValue, current: false, old: true, serverListsIt: false)))
            #expect(try removal.decode(String.self, at: "outcome") == "done")
            #expect(offeredAfter == "done")
            #expect(!listingAfter.contains { $0.old })
            #expect(salvageAfterRelaunch == [salvaged])
            #expect(!third.hasExited)
        }
    }

    /// The source's previous owner is yielding when the new store's salvage begins: it is finishing a `/sync` response
    /// whose body the proxy lets through a hundred bytes per tenth of a second of its virtual clock, which carries a room
    /// key only the old device received (build note d). The salvage merges what the source holds but leaves it `running`
    /// while the old owner holds `owner.lock`; once the proxy lets the body through, the old owner commits the key and
    /// releases, and the salvage records the source `done` with that key's session as well, so its message decrypts in
    /// the new store.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)), arguments: SalvageProfile.allCases)
    func aSourceIsDoneOnlyAfterItsYieldingOwnerCommittedItsLastResponse(_ profile: SalvageProfile) async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let rig = SalvageRig(scenario: scenario)
            let user = try await scenario.instance.registerUser(prefix: "salvheld")
            let host = try await scenario.launch(.app)
            let old = try await host.signIn(user, homeserver: scenario.homeserver)
            let oldDevice = try rig.device(of: old)
            try await host.waitForOwning(old, timeout: .seconds(90))
            try await rig.waitForDeviceKeys(of: user, device: oldDevice)
            let nio = try await scenario.peer("salvheldnio")
            let room = try await nio.createRoom(name: "Held", encryption: .encrypted, invite: [user.userID])
            try await scenario.join(room, user: user)
            try await nio.syncOnce()
            let early = try await nio.sendText("before the hold", to: room)
            try await eventually("the old store holds the first session", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await host.sessions(of: old).count == 1
            }
            let token = try await eventuallyFinds("the old device's token", timeout: .seconds(30), interval: .milliseconds(100)) {
                try await scenario.proxy.log().last { $0.path.hasSuffix("/sync") && $0.accessToken != nil }?.accessToken
            }
            _ = try await scenario.proxy.addRule(ProxyMatch(path: "/sync$", since: .present, token: token), .throttle(bytesPerSecond: 1_000))
            let kick = try await nio.sendText("before the held response", to: room)
            try await eventually("the old store places the last message before the hold", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await host.eventStates([kick], account: old).first?.placements ?? 0 > 0
            }
            _ = try await nio.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            let held = try await nio.sendText("held for the old device", to: room)
            try await eventually("the proxy holds a sync body for the old device", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await scenario.proxy.log().contains { entry in
                    entry.accessToken == token && entry.path.hasSuffix("/sync") && entry.status == 200 && entry.progress == .inFlight && entry.bytesOut > 0
                }
            }
            try await rig.revoke(oldDevice, of: user)
            try await host.submitText("after the revocation", to: room, account: old)
            try await eventually("the old account is retired", timeout: .seconds(120), interval: .milliseconds(200)) {
                try rig.stage(of: old)?.hasPrefix("4 03") == true
            }

            // Act
            let new = try await host.signIn(user, homeserver: scenario.homeserver)
            let begun = try await eventuallyFinds("the salvage begins", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await host.salvage(of: new).first { $0.source == old.rawValue }
            }
            let sessionsWhileHeld = try await host.sessions(of: new).count
            let oldSessionsWhileHeld = try await host.sessions(of: old).count
            try await eventually("the held response reaches the old owner", timeout: .seconds(120), interval: .milliseconds(20)) {
                try await scenario.proxy.advanceClock(by: .seconds(1))
                return try await !scenario.proxy.log().contains { $0.accessToken == token && $0.progress == .inFlight }
            }
            try await host.waitForLeaseEnd(of: old, timeout: .seconds(120))
            let done = try await eventuallyFinds("the salvage finishes", timeout: .seconds(180), interval: .milliseconds(200)) {
                try await host.salvage(of: new).first { $0.state == "done" }
            }
            let states = try await host.paginate(room, of: new, until: [early, held])
            let oldSessionsAfter = try await host.sessions(of: old).count
            let sessionsAfter = try await host.sessions(of: new).count

            // Assert
            #expect(begun.state == "running")
            #expect(sessionsWhileHeld == oldSessionsWhileHeld)
            #expect(oldSessionsAfter == oldSessionsWhileHeld + 1)
            #expect(done.merged == Int64(oldSessionsAfter))
            #expect(sessionsAfter == oldSessionsAfter)
            #expect(states.map(\.body) == ["before the hold", "held for the old device"])
        }
    }
}

/// The proxy profiles every W12.5 system test runs under (PLAN W12.5: W13.1 does not cover this package).
enum SalvageProfile: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// No profile.
    case plain
    /// `spec-minimum`: every optional field the spec lets a server omit is omitted.
    case specMinimum
    /// `hostile`: duplicated events, rooms in two sections, far-future timestamps, malformed items.
    case hostile

    /// The profiles of the variant.
    var profiles: [ProxyProfile] {
        switch self {
        case .plain: []
        case .specMinimum: [.specMinimum]
        case .hostile: [.hostile]
        }
    }

    /// The variant's name in test output.
    var testDescription: String {
        rawValue
    }
}
