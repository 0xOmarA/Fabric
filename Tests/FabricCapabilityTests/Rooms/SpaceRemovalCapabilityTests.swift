import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Remove from Space through the app as it ships (DESIGN.md 3.16.5): Bob, a nio client, made a space with a room in it
/// and Alice is a member of the space. Alice browses the space through its details; the row's context menu offers Remove
/// from Space only when her power in the space allows `m.space.child`, and choosing it takes the room out of the space at
/// tuwunel, which Bob's nio reads in the space's state.
///
/// Breakage (recorded 2026-11-13): without the window's removal, the row has no context menu, and the first test stops
/// at "one row of Design with Remove from Space".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SpaceRemovalCapabilityTests {
    /// Bob makes Alice an admin of the space. Her row of Design offers Remove from Space; choosing it drops the row, the
    /// space's hierarchy at tuwunel no longer lists Design, and the space's `m.space.child` for Design is emptied.
    @Test func removeFromSpaceTakesTheRoomOutAtTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let space = try await scenario.server.createRoom(
                as: bob.account, CapabilityRoomSetup(name: "Guild", joinRule: .publicRoom, members: [alice], isSpace: true))
            let design = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Design", joinRule: .publicRoom))
            try await scenario.server.addChild(design, to: space, as: bob.account)
            try await scenario.server.setPowerLevel(of: alice.userID, to: 100, in: space, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.chooseSpace(space)
            let page = try await app.browse(space)
            let listed = try await scenario.server.children(of: space, as: bob.account)

            // Act
            try await app.chooseMenuItem(L10n.spaceRemoveFromSpace(), ofRoomNamed: "Design", in: page)
            try await app.settle("the row gone and the space without Design at tuwunel", untilAsync: {
                guard !page.model.state.children.contains(where: { $0.id == design }) else {
                    return false
                }
                return (try? await scenario.server.children(of: space, as: bob.account).contains(design)) == false
            })

            // Assert
            let edge = try await bob.stateHistory(in: space).latest("m.space.child", stateKey: design.rawValue)
            #expect(listed == [design])
            #expect(edge?.sender == alice.userID)
            #expect(edge?.strings("via") == nil)
            #expect(try await scenario.server.children(of: space, as: bob.account).isEmpty)
        }
    }

    /// Alice is an ordinary member of the space: once the app has read her power, her row of Design has no context menu,
    /// and the space still lists Design at tuwunel.
    @Test func removeFromSpaceIsAbsentBelowTheChildLevel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let space = try await scenario.server.createRoom(
                as: bob.account, CapabilityRoomSetup(name: "Guild", joinRule: .publicRoom, members: [alice], isSpace: true))
            let design = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Design", joinRule: .publicRoom))
            try await scenario.server.addChild(design, to: space, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.chooseSpace(space)

            // Act
            let page = try await app.browse(space)
            try await app.settle("the app at rest after reading Alice's power") { true }
            await app.act { page.view.layoutSubtreeIfNeeded() }

            // Assert
            let rows = page.view.descendants(of: RoomRowView.self).filter { ($0.accessibilityLabel() ?? "").hasPrefix("Design, ") }
            #expect(rows.count == 1)
            #expect(rows.allSatisfy { $0.menu == nil })
            #expect(try await scenario.server.children(of: space, as: bob.account) == [design])
        }
    }
}

extension CapabilityApp {
    /// Chooses the context menu item titled `title` on the row of the room named `name` that `page` draws now, as a
    /// secondary click and a choice in the menu do.
    func chooseMenuItem(_ title: String, ofRoomNamed name: String, in page: NSViewController) async throws {
        await act { page.view.layoutSubtreeIfNeeded() }
        let rows = page.view.descendants(of: RoomRowView.self).filter { ($0.accessibilityLabel() ?? "").hasPrefix("\(name), ") }
        guard rows.count == 1, let menu = rows[0].menu, let index = menu.items.firstIndex(where: { $0.title == title }) else {
            throw CapabilityFailure.noForm("one row of \(name) with \(title)")
        }
        await act { menu.performActionForItem(at: index) }
    }
}
