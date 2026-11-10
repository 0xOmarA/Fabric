import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Room settings through the app as it ships (PLAN W15.2; trace row CAP-room-settings): Alice signs in through the
/// window and changes a room's name and topic from its details' Settings tab; Bob is a nio client in the room. The
/// changes are read in the room's state at tuwunel and in its history as Bob's nio reads it; the reverse, Bob renaming
/// the room or changing its topic, shows in Alice's room list and in her open Settings tab.
///
/// Breakages (recorded 2026-11-09), one per test: the name written as `m.room.topic`, Since They Joined written as
/// `invited`, the summary keeping a room's first name, the Settings tab's watch unwired from the details sheet (the
/// state before the fix that test found), and an edit sheet saving the whole settings it read when it opened (the state
/// before the fix the last test found): each comes to rest before its effect or reads the wrong state at tuwunel.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsCapabilityTests {
    /// Alice renames her room in the Settings tab's Name and Photo sheet and changes its topic in Edit Topic: tuwunel's
    /// state holds both from her, Bob's nio reads both in the room's history, both saves report applied, and the room
    /// list shows the new name.
    @Test func roomSettingsNameAndTopicReachNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", topic: "Weekly", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()

            // Act
            try await app.edit(.name, to: "Plans 2026", in: tab)
            let named = tab.model.state
            try await app.edit(.topic, to: "Quarterly planning", in: tab)
            let topical = tab.model.state
            try await app.settle("the new name in the list") { (try? app.listTitle(of: room)) == "Plans 2026" }

            // Assert
            let state = try await scenario.server.state(of: room, as: bob.account)
            let history = try await bob.stateHistory(in: room)
            let name = state.latest("m.room.name")
            let topic = state.latest("m.room.topic")
            #expect(name?.string("name") == "Plans 2026")
            #expect(name?.sender == alice.userID)
            #expect(topic?.string("topic") == "Quarterly planning")
            #expect(topic?.sender == alice.userID)
            #expect(history.all("m.room.name").values("name") == ["Plans", "Plans 2026"])
            #expect(history.all("m.room.topic").values("topic") == ["Weekly", "Quarterly planning"])
            guard case .saved(let nameResults) = named, case .saved(let topicResults) = topical else {
                Issue.record("the saves ended \(named) and \(topical)")
                return
            }
            #expect(nameResults.map(\.change) == [.name("Plans 2026")])
            #expect(nameResults.map(\.outcome) == [.applied])
            #expect(topicResults.map(\.change) == [.topic("Quarterly planning")])
            #expect(topicResults.map(\.outcome) == [.applied])
        }
    }

    /// Alice lets people ask to join her room in the Settings tab's Who Can Join and keeps its history to members since
    /// they joined in Who Can Read History: tuwunel's state holds both from her, Bob's nio reads both in the room's
    /// history, and both saves report applied.
    @Test func roomSettingsWhoCanJoinAndHistoryReachNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()

            // Act
            try await app.choose(SettingsWords.joinRule(.knock), for: .joinRule, in: tab)
            let ruled = tab.model.state
            try await app.choose(SettingsWords.history(.joined), for: .history, in: tab)
            let historied = tab.model.state

            // Assert
            let state = try await scenario.server.state(of: room, as: bob.account)
            let history = try await bob.stateHistory(in: room)
            let rule = state.latest("m.room.join_rules")
            let visibility = state.latest("m.room.history_visibility")
            #expect(rule?.string("join_rule") == "knock")
            #expect(rule?.sender == alice.userID)
            #expect(visibility?.string("history_visibility") == "joined")
            #expect(visibility?.sender == alice.userID)
            #expect(history.all("m.room.join_rules").values("join_rule") == ["invite", "knock"])
            #expect(history.all("m.room.history_visibility").values("history_visibility") == ["shared", "joined"])
            guard case .saved(let ruleResults) = ruled, case .saved(let historyResults) = historied else {
                Issue.record("the saves ended \(ruled) and \(historied)")
                return
            }
            #expect(ruleResults.map(\.change) == [.joinRule(.knock)])
            #expect(ruleResults.map(\.outcome) == [.applied])
            #expect(historyResults.map(\.change) == [.history(.joined)])
            #expect(historyResults.map(\.outcome) == [.applied])
        }
    }

    /// Bob renames the room from nio: Alice's room list shows the new name.
    @Test func renameFromNioShowsInTheRoomList() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the room listed under its name") { (try? app.listTitle(of: room)) == "Plans" }

            // Act
            try await bob.rename(room, to: "Plans 2026")
            try await app.settle("the new name in the list") { (try? app.listTitle(of: room)) == "Plans 2026" }

            // Assert
            #expect(try app.listTitle(of: room) == "Plans 2026")
        }
    }

    /// Bob, an admin too, renames the room and changes its topic from nio while Alice has its Settings tab open: the
    /// tab shows the new name and topic, so her next edit starts from them.
    @Test func settingsChangedFromNioShowInTheOpenSettingsTab() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(
                as: alice, CapabilityRoomSetup(name: "Plans", topic: "Weekly", members: [bob.account], membersAreAdmins: true))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()

            // Act
            try await bob.rename(room, to: "Plans 2026")
            try await bob.setTopic("Quarterly planning", of: room)
            try await app.settle("the new name and topic in the Settings tab") {
                tab.model.settingsShown.name == "Plans 2026" && tab.model.settingsShown.topic == "Quarterly planning"
            }

            // Assert
            guard case .editing(let shown) = tab.model.state else {
                Issue.record("the Settings tab is \(tab.model.state)")
                return
            }
            #expect(shown.name == "Plans 2026")
            #expect(shown.topic == "Quarterly planning")
        }
    }

    /// Alice has Edit Topic open with a new topic typed when Bob, an admin too, closes the room to invited people only and
    /// renames it from nio; she then presses Save Changes. Her save is the topic alone: tuwunel keeps Bob's rule and
    /// name, holds her topic, and nio reads no rule or name from her after Bob's.
    @Test func roomSettingsEditSheetSavesOnlyItsSectionOverAnotherMembersChanges() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(
                as: alice, CapabilityRoomSetup(name: "Plans", topic: "Weekly", joinRule: .knock, members: [bob.account], membersAreAdmins: true))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()
            let sheet = try await app.startEdit(.topic, typing: "Quarterly planning", in: tab)

            // Act
            try await bob.setJoinRule(.invite, of: room)
            try await bob.rename(room, to: "Plans 2026")
            try await app.settle("Bob's rule and name in the Settings tab") {
                tab.model.settingsShown.joinRule == .invite && tab.model.settingsShown.name == "Plans 2026"
            }
            try await app.saveEdit(sheet, of: .topic, in: tab)
            let saved = tab.model.state

            // Assert
            let state = try await scenario.server.state(of: room, as: bob.account)
            let history = try await bob.stateHistory(in: room)
            let rule = state.latest("m.room.join_rules")
            let name = state.latest("m.room.name")
            let topic = state.latest("m.room.topic")
            #expect(rule?.string("join_rule") == "invite")
            #expect(rule?.sender == bob.account.userID)
            #expect(name?.string("name") == "Plans 2026")
            #expect(name?.sender == bob.account.userID)
            #expect(topic?.string("topic") == "Quarterly planning")
            #expect(topic?.sender == alice.userID)
            #expect(history.all("m.room.join_rules").last?.sender == bob.account.userID)
            #expect(history.all("m.room.name").values("name") == ["Plans", "Plans 2026"])
            #expect(history.all("m.room.topic").values("topic") == ["Weekly", "Quarterly planning"])
            guard case .saved(let results) = saved else {
                Issue.record("the save ended \(saved)")
                return
            }
            #expect(results.map(\.change) == [.topic("Quarterly planning")])
            #expect(results.map(\.outcome) == [.applied])
        }
    }
}
