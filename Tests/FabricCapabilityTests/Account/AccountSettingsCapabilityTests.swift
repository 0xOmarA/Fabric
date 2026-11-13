import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Account settings through the app as it ships (PLAN W15.2; trace row CAP-account-settings): the rows of Settings ›
/// Account Information against tuwunel and a nio Bob. The Status field sets the account's status message, and a status
/// set in another client shows there; Show when I'm online hides and shows the account's presence; Share my time zone
/// sets and removes the `m.tz` profile field (tuwunel advertises v1.16); Change Password… changes the password the server
/// signs in with; the email and phone card lists what the server holds. The oracles are the presence tuwunel serves and
/// nio's client reads, tuwunel's profile, its login and its `/account/3pid`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountSettingsCapabilityTests {
    /// Alice types "Back at three" into the Status field and commits it: tuwunel serves it as her `status_msg`, to Bob
    /// as to nio's client. She then sets "On the train" in another client: the Status field shows that one.
    @Test(arguments: HomeserverKind.allCases) func accountSettingsStatusReachesNioAndTuwunelAndFollowsAStatusSetElsewhere(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the online status read") { form.facts.showOnline != nil }

            // Act
            await app.perform(.setStatus("Back at three"), on: form)
            try await app.settle("the status in Account Information") { form.facts.status == "Back at three" }
            let atTuwunel = try await scenario.server.presence(of: alice.userID, as: bob.account)
            let atNio = try await bob.presence(of: alice.userID)
            try await scenario.server.setPresence("online", status: "On the train", of: alice)
            try await app.settle("the status set elsewhere in Account Information") { form.facts.status == "On the train" }
            let followed = form.facts.status

            // Assert
            #expect(atTuwunel.statusMessage == "Back at three")
            #expect(atNio.statusMessage == "Back at three")
            #expect(atTuwunel.presence == "online")
            #expect(followed == "On the train")
            #expect(form.facts.showOnline == true)
        }
    }

    /// Alice unchecks Show when I'm online: tuwunel serves her presence to Bob as offline, as nio's client reads it, and
    /// the form keeps the box unchecked; checking it again brings her back online.
    @Test(arguments: HomeserverKind.allCases) func showWhenOnlineHidesAndShowsThePresenceAtNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            let server = scenario.server
            try await app.settle("Alice online at tuwunel", untilAsync: {
                guard form.facts.showOnline == true else {
                    return false
                }
                return (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "online"
            })

            // Act
            await app.perform(.showOnline(false), on: form)
            try await app.settle("Alice offline at tuwunel", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "offline"
            })
            let hiddenAtNio = try await bob.presence(of: alice.userID)
            let hiddenInForm = form.facts.showOnline
            await app.perform(.showOnline(true), on: form)
            try await app.settle("Alice online again at tuwunel", untilAsync: {
                (try? await server.presence(of: alice.userID, as: bob.account))?.presence == "online"
            })

            // Assert
            #expect(hiddenAtNio.presence == "offline")
            #expect(hiddenInForm == false)
            #expect(form.facts.showOnline == true)
            #expect(form.facts.failure == nil)
        }
    }

    /// Alice checks Share my time zone: tuwunel's profile holds her `m.tz` as the Mac's zone (GMT in the composition's
    /// test column); unchecking it removes the field.
    @Test(arguments: HomeserverKind.allCases) func shareMyTimeZoneSetsAndRemovesTz(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Share my time zone offered") { form.facts.shareTimeZone == false }
            let server = scenario.server

            // Act
            await app.perform(.shareTimeZone(true), on: form)
            try await app.settle("m.tz at tuwunel", untilAsync: { (try? await server.profileField("m.tz", of: alice.userID, as: alice)) != nil })
            let shared = try await server.profileField("m.tz", of: alice.userID, as: alice)
            let checked = form.facts.shareTimeZone
            await app.perform(.shareTimeZone(false), on: form)
            try await app.settle("m.tz gone from tuwunel", untilAsync: {
                (try? await server.profileField("m.tz", of: alice.userID, as: alice)) == .some(nil)
            })

            // Assert
            #expect(shared == TimeZone.gmt.identifier)
            #expect(checked == true)
            #expect(form.facts.shareTimeZone == false)
            #expect(form.facts.failure == nil)
        }
    }

    /// Alice changes her password through Change Password…, giving her current one: the sheet says it was changed, and
    /// tuwunel then signs her in with the new password and no longer with the old.
    @Test(arguments: HomeserverKind.allCases) func changePasswordChangesWhatTuwunelSignsInWith(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Change Password… offered") { form.facts.password == .change }
            let newPassword = "A fresh Passphrase, 2026"

            // Act
            await app.perform(.changePassword, on: form)
            await app.perform(.submitPassword(current: alice.password, new: newPassword, signOutOthers: false), on: form)
            do {
                try await app.settle("the change answered") { form.passwordSheet != .sending }
            } catch {
                Issue.record("the password sheet rested in \(String(describing: form.passwordSheet)); surfaces \(app.surfaces.events)")
                throw error
            }
            let answered = form.passwordSheet

            let newAccepted = try await scenario.server.acceptsPassword(newPassword, of: alice.userID)
            let oldAccepted = try await scenario.server.acceptsPassword(alice.password, of: alice.userID)

            // Assert
            #expect(answered == .changed)
            #expect(newAccepted)
            #expect(!oldAccepted)
        }
    }

    /// The email and phone card lists what tuwunel holds for the account (`GET /account/3pid`): none for a new account,
    /// which the card shows as its empty state, with the add pull-down still drawn under it.
    @Test(arguments: HomeserverKind.allCases) func emailAndPhoneListShowsWhatTuwunelHolds(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)

            // Act
            let form = try await app.openAccountInformation()
            try await app.settle("the email and phone list read") {
                if case .listed = form.facts.contacts { true } else { false }
            }
            let atTuwunel = try await scenario.server.contacts(of: alice)

            // Assert
            guard case .listed(let listed) = form.facts.contacts else {
                Issue.record("the card is \(String(describing: form.facts.contacts))")
                return
            }
            #expect(listed == atTuwunel.map { String($0.split(separator: ":", maxSplits: 1).last ?? "") })
            #expect(listed.isEmpty)
        }
    }
}
