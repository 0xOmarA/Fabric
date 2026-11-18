import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStrings
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Leaving an identity server that finds the account by its addresses asks first (A7). Before, None (or another server)
/// only edited `m.identity_server`: the person stayed findable by their email at the old server, the boxes that would
/// stop it were gone, and nothing was said. Against tuwunel and the identity server stand-in, which plays the
/// homeserver's half of `/account/3pid/unbind`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityServerLeaveCapabilityTests {
    /// The address bound at the stand-in.
    static let address = "alice@example.org"

    /// None while the stand-in finds Alice by her email: Server Settings ask, naming the address, and change nothing yet;
    /// Continue stops the address at the stand-in, then writes `"base_url": null`.
    @Test func noneAsksFirstAndStopsBeingFindableBeforeSwitching() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, identity, alice) = try await Self.findable(scenario)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer?.current == .server("id.capability.test") }

            // Act
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("the question") { form.identityServerLeave != nil }
            let asked = form.identityServerLeave
            let whileAsking = try await scenario.accountData("m.identity_server", of: alice)
            let boundWhileAsking = identity.bindings
            await app.perform(.identityServer(.leave(stopping: [Self.address])), on: form)
            try await app.settle("None") { form.facts.identityServer?.current == IdentityServerShown.none }
            let turnedOff = try await scenario.accountData("m.identity_server", of: alice)

            // Assert
            #expect(asked?.server == "id.capability.test")
            #expect(asked?.addresses == [Self.address])
            #expect(asked?.problem == nil)
            #expect(whileAsking == ["base_url": .string("https://id.capability.test")])
            #expect(boundWhileAsking.count == 1)
            #expect(identity.unbinds == [Self.address])
            #expect(identity.bindings.isEmpty)
            #expect(turnedOff == ["base_url": .null])
            #expect(form.identityServerLeave == nil)
        }
    }

    /// A stop the server refuses is said under the boxes, and the identity server stays as it was.
    @Test func aRefusedStopIsSaidAndNothingSwitches() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, identity, alice) = try await Self.findable(scenario)
            identity.refuseUnbinds(true)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer?.current == .server("id.capability.test") }

            // Act
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("the question") { form.identityServerLeave != nil }
            await app.perform(.identityServer(.leave(stopping: [Self.address])), on: form)
            try await app.settle("the refusal said") { form.identityServerLeave?.problem != nil }
            let said = form.identityServerLeave
            let kept = try await scenario.accountData("m.identity_server", of: alice)

            // Assert
            #expect(said?.problem == L10n.identityServerLeaveStopFailed(address: Self.address, server: "id.capability.test"))
            #expect(said?.stopping == false)
            #expect(kept == ["base_url": .string("https://id.capability.test")])
            #expect(form.facts.identityServer?.current == .server("id.capability.test"))
            #expect(identity.bindings.count == 1)
        }
    }

    /// Cancel stops nothing and switches nothing; an address unchecked is not stopped, and the switch goes ahead.
    @Test func cancelChangesNothingAndAnUncheckedAddressStaysFindable() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, identity, alice) = try await Self.findable(scenario)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer?.current == .server("id.capability.test") }

            // Act
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("the question") { form.identityServerLeave != nil }
            await app.perform(.identityServer(.stay), on: form)
            let afterCancel = try await scenario.accountData("m.identity_server", of: alice)
            let unbindsAfterCancel = identity.unbinds
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("the question again") { form.identityServerLeave != nil }
            await app.perform(.identityServer(.leave(stopping: [])), on: form)
            try await app.settle("None") { form.facts.identityServer?.current == IdentityServerShown.none }

            // Assert
            #expect(afterCancel == ["base_url": .string("https://id.capability.test")])
            #expect(unbindsAfterCancel.isEmpty)
            #expect(identity.unbinds.isEmpty)
            #expect(identity.bindings.count == 1)
        }
    }

    /// The question from the real Settings window, which no real-app row can reach (a test copy trusts no identity
    /// server's certificate, row B21): None chosen through Server Settings' own identity server pop-up in the Settings
    /// window (its action, as choosing the item sends it; no menu is opened) asks, naming the address, and writes nothing;
    /// Continue stops the address and writes None, and the pop-up then shows None. The sheet itself is drawn and pressed
    /// in `IdentityServerLeaveRenders` (a test copy orders no sheet: `SurfacePresentation.offscreen`).
    @Test func noneFromTheSettingsWindowsPopUpAsksBeforeItWrites() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, identity, alice) = try await Self.findable(scenario)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer?.current == .server("id.capability.test") }
            let settings = try #require(try app.window.settings?.window, "no Settings window")
            let none = L10n.identityServerNone()
            var popUp: NSPopUpButton?
            try await app.settle("the identity server pop-up in the Settings window") {
                settings.contentView?.layoutSubtreeIfNeeded()
                popUp = settings.contentView?.descendants(of: NSPopUpButton.self).first { $0.itemTitles.contains(none) }
                return popUp != nil
            }
            let chooser = try #require(popUp)
            let before = chooser.titleOfSelectedItem

            // Act
            await app.act {
                chooser.selectItem(withTitle: none)
                _ = chooser.sendAction(chooser.action, to: chooser.target)
            }
            try await app.settle("the question") { form.identityServerLeave != nil }
            let asked = form.identityServerLeave
            let whileAsking = try await scenario.accountData("m.identity_server", of: alice)
            await app.perform(.identityServer(.leave(stopping: [Self.address])), on: form)
            try await app.settle("None") { form.facts.identityServer?.current == IdentityServerShown.none }
            var shown: String?
            try await app.settle("the pop-up to show None") {
                settings.contentView?.layoutSubtreeIfNeeded()
                shown = settings.contentView?.descendants(of: NSPopUpButton.self).first { $0.itemTitles.contains(none) }?.titleOfSelectedItem
                return shown == none
            }
            let turnedOff = try await scenario.accountData("m.identity_server", of: alice)

            // Assert
            #expect(before == "id.capability.test")
            #expect(asked?.addresses == [Self.address])
            #expect(asked?.server == "id.capability.test")
            #expect(whileAsking == ["base_url": .string("https://id.capability.test")])
            #expect(identity.unbinds == [Self.address])
            #expect(turnedOff == ["base_url": .null])
            #expect(shown == none)
        }
    }

    /// Alice with her email bound at the stand-in, the stand-in chosen, signed in; the app, the stand-in and Alice.
    static func findable(_ scenario: CapabilityScenario) async throws -> (CapabilityApp, IdentityServerStandIn, TestAccount) {
        let alice = try await scenario.server.registerUser(prefix: "alice")
        try await scenario.giveEmail(Self.address, to: alice)
        try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
        let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice)
        identity.bind(StandInAddress(medium: "email", address: Self.address), to: alice.userID.rawValue)
        _ = try await app.signIn(alice)
        return (app, identity, alice)
    }
}
