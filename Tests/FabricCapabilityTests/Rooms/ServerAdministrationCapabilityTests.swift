import AppKit
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Server Administration through the app as it ships (`admin.md`: `PUT /_matrix/client/v1/admin/suspend/{userId}`;
/// DESIGN 3.13.16): the server's operator, an administrator, signs in, opens Bob's member menu in a room they share and
/// takes Server Administration; the sheet reads Bob not suspended; Suspend Account asks first, and once confirmed Bob's
/// own client is refused a message with `M_USER_SUSPENDED`; lifting the suspension asks nothing and Bob can send again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerAdministrationCapabilityTests {
    /// On tuwunel, which grants its administrator suspend and lock in `m.account_moderation`.
    @Test func anAdministratorSuspendsAndRestoresAUserWhoseClientMeetsIt() async throws {
        try await CapabilityScenario.run(on: .tuwunel) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let admin = try scenario.server.tenant.operatorAccount()
            let room = try await scenario.server.createRoom(as: admin, CapabilityRoomSetup(name: scenario.server.ownName("Plans"), invite: [bob.user], members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(admin)
            try await app.open(room)
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .members) }
            try await app.settle("the server's grant read") { !window.details.administered.isEmpty }
            let menu = try #require(window.memberMenu(of: bob.user, in: room))
            let index = try #require(menu.items.firstIndex { $0.title == L10n.serverAdminTitle() }, "\(menu.items.map(\.title))")
            await app.act { menu.performActionForItem(at: index) }
            let sheet = try #require(window.details.administration)
            try await app.settle("Bob's state read") { sheet.content.suspend == .shown(isOn: false) }

            // Act
            await app.act { Self.box(L10n.serverAdminSuspend(), in: sheet)?.performClick(nil) }
            try await app.settle("Bob suspended") { sheet.content.suspend == .shown(isOn: true) }
            let whileSuspended = try await bob.request(
                .put, "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/suspended-1", body: ["msgtype": "m.text", "body": "hello"])
            await app.act { Self.box(L10n.serverAdminSuspend(), in: sheet)?.performClick(nil) }
            try await app.settle("Bob's suspension lifted") { sheet.content.suspend == .shown(isOn: false) }
            let afterwards = try await bob.request(
                .put, "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/restored-1", body: ["msgtype": "m.text", "body": "hello again"])

            // Assert
            #expect(whileSuspended.status == 403 && whileSuspended.body.contains("M_USER_SUSPENDED"), "\(whileSuspended.status) \(whileSuspended.body)")
            #expect(afterwards.status == 200, "\(afterwards.status) \(afterwards.body)")
            #expect(app.prompts.confirmations.count == 1, "lifting the suspension asked a question")
            #expect(sheet.content.problem == nil)
        }
    }

    /// On Synapse, which grants its administrator neither (the app reads no grant from its capabilities): Bob's member
    /// menu offers no Server Administration, so no control is shown that the server would refuse.
    @Test func synapseGrantsNothingSoTheMenuOffersNothing() async throws {
        try await CapabilityScenario.run(on: .synapse) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let admin = try scenario.server.tenant.operatorAccount()
            let room = try await scenario.server.createRoom(as: admin, CapabilityRoomSetup(name: scenario.server.ownName("Plans"), invite: [bob.user], members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(admin)
            try await app.open(room)
            let window = try app.window

            // Act
            await app.act { window.openConversationDetails(tab: .members) }
            try await app.settle("Bob in the members") { window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == bob.user } == true }
            let granted = (try? await app.settle("a grant read") { !window.details.administered.isEmpty }) != nil
            let titles = window.memberMenu(of: bob.user, in: room)?.items.map(\.title) ?? []

            // Assert
            #expect(!granted, "the app came to rest with a grant read from Synapse")
            #expect(!titles.contains(L10n.serverAdminTitle()), "\(titles)")
        }
    }

    /// The switch titled `title` in `sheet`.
    static func box(_ title: String, in sheet: ServerAdministrationSheet) -> DetailsCheckbox? {
        descendants(of: sheet.view).compactMap { $0 as? DetailsCheckbox }.first { $0.accessibilityLabel() == title }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
