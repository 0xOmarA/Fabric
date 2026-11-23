import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// A ringing call reaches VoiceOver and keyboard users in the production window wherever they are (DESIGN.md 3.25.3,
/// 3.29.6): VoiceOver hears once, at high priority, who calls and how, and Window › Answer Call and Decline Call
/// answer or decline it while another conversation is shown and with Settings open, as the mirror's Accept and Not Now
/// do. No sound plays: the mirror is silent and the scene's devices are the silent test devices.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RingKeyboardCompositionTests {
    /// The ring in the first conversation, the second shown: the announcement is the mirror's own label, made once, at
    /// high priority; Fabric going to the background and back brings the mirror back without a second announcement.
    @Test func aRingIsAnnouncedOnceWithWhoCallsAndHow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        try await open.showRoomWithRows(open.rooms[1])
        let calls = open.session.calls
        let room = open.rooms[0]
        let before = open.scene.announcements.spoken.count

        // Act
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let label = calls.coordinator.ringPanel(for: room)?.row.accessibilityLabel()
        let first = Array(open.scene.announcements.spoken.dropFirst(before))
        let priority = open.scene.announcements.priorities.last
        open.scene.activity.set(.inactive)
        open.scene.activity.set(.active)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        let again = Array(open.scene.announcements.spoken.dropFirst(before))
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(label?.hasPrefix("Video call from ") == true || label?.hasPrefix("Voice call from ") == true, "\(label ?? "no label")")
        #expect(first == [label].compactMap(\.self), "\(first)")
        #expect(priority == .high)
        #expect(again == first, "\(again)")
    }

    /// Window › Answer Call and Decline Call: disabled with nothing ringing; enabled while the first conversation rings and
    /// the second is shown, also with Settings open in front; Answer Call answers (the call window opens and nothing
    /// rings) without changing the shown conversation; a second ring, in the shown conversation, is declined by Decline
    /// Call (nothing rings and no call window opens for it). Both Window menu items start unassigned.
    @Test func answerAndDeclineCallWorkFromAnywhere() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        let other = open.rooms[1]
        let engine = open.scene.callMedia.engine
        let transport = open.scene.transport
        let firstRoom = "/_matrix/client/v3/rooms/\(room.rawValue)/send/"
        let answerPrefix = firstRoom + "m.call.answer/"
        let hangupPrefix = firstRoom + "m.call.hangup/"
        let declinePrefix = "/_matrix/client/v3/rooms/\(other.rawValue)/send/m.call.reject/"
        transport.answer(.put, pathPrefix: answerPrefix, status: 200, body: #"{"event_id":"$answer:fabric.test"}"#)
        transport.answer(.put, pathPrefix: firstRoom + "m.call.candidates/", status: 200, body: #"{"event_id":"$candidates:fabric.test"}"#)
        transport.answer(.put, pathPrefix: hangupPrefix, status: 200, body: #"{"event_id":"$hangup:fabric.test"}"#)
        transport.answer(.put, pathPrefix: declinePrefix, status: 200, body: #"{"event_id":"$declined:fabric.test"}"#)
        let windowMenu = try #require(window.menuBar.menu.items.compactMap(\.submenu).first { $0.title == L10n.menuWindow() })
        let answer = try #require(windowMenu.items.first { $0.action == FabricMenuAction.answerCall.selector })
        let decline = try #require(windowMenu.items.first { $0.action == FabricMenuAction.declineCall.selector })
        let idle = (window.router.validateMenuItem(answer), window.router.validateMenuItem(decline))
        let ring = { (call: String, room: RoomId) async throws in
            await calls.registry.receive(
                try CallShellCompositionTests.aliceInvite(call: call), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
            await open.scene.settle {
                calls.coordinator.ringingRooms == [room] && window.router.validateMenuItem(decline)
            }
        }

        // Act
        try await ring("first-call", room)
        window.openSettings(.notifications)
        _ = await open.scene.rest()
        let ringing = (window.router.validateMenuItem(answer), window.router.validateMenuItem(decline))
        window.router.perform(.answerCall, sender: answer)
        await open.scene.settle {
            calls.coordinator.window(for: room) != nil && calls.coordinator.ringingRooms.isEmpty && !engine.prepared.isEmpty
        }
        let prepared = try #require(engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: prepared)
        await transport.waitForRequests(1, .put, prefix: answerPrefix)
        _ = await open.scene.rest()
        let answered = (window: calls.coordinator.window(for: room) != nil, shown: open.session.shownRoom)
        await calls.registry.hangUp(in: room)
        await transport.waitForRequests(1, .put, prefix: hangupPrefix)
        await open.scene.settle { !calls.hasActiveCall }
        try await ring("second-call", other)
        window.router.perform(.declineCall, sender: decline)
        await transport.waitForRequests(1, .put, prefix: declinePrefix)
        await open.scene.settle { calls.coordinator.ringingRooms.isEmpty }
        let declined = (
            ringing: calls.coordinator.ringingRooms, panel: calls.coordinator.ringPanel(for: other) == nil,
            window: calls.coordinator.window(for: other) == nil
        )
        let declinesSent = transport.requests(.put, under: declinePrefix).count
        let afterwards = (window.router.validateMenuItem(answer), window.router.validateMenuItem(decline))
        await open.close()

        // Assert
        #expect(answer.title == L10n.menuAnswerCall() && answer.keyEquivalent.isEmpty)
        #expect(decline.title == L10n.menuDeclineCall() && decline.keyEquivalent.isEmpty)
        #expect(idle == (false, false))
        #expect(ringing == (true, true))
        #expect(answered.window && answered.shown == open.rooms[1])
        #expect(declinesSent == 1 && declined.ringing.isEmpty && declined.panel && declined.window)
        #expect(afterwards == (false, false))
    }

    /// The first call's hangup is still awaiting a reply when the second call rings and Decline Call stops its ring.
    /// Each press waits for the menu item to enable. The coordinator can show a ring before the menu knows about it.
    @Test func declineStopsTheRingWhileTheLastCallsHangupIsStillOnTheWire() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        let other = open.rooms[1]
        let windowMenu = try #require(window.menuBar.menu.items.compactMap(\.submenu).first { $0.title == L10n.menuWindow() })
        let answer = try #require(windowMenu.items.first { $0.action == FabricMenuAction.answerCall.selector })
        let decline = try #require(windowMenu.items.first { $0.action == FabricMenuAction.declineCall.selector })
        let transport = open.scene.transport
        let engine = open.scene.callMedia.engine
        let sendPrefix = "/_matrix/client/v3/rooms/\(room.rawValue)/send/"
        let answerPrefix = sendPrefix + "m.call.answer/"
        let hangupPrefix = sendPrefix + "m.call.hangup/"
        let heldHangup = { transport.heldKeys.first { $0.hasPrefix("\(HTTPMethod.put) \(hangupPrefix)") } }
        transport.answer(.put, pathPrefix: answerPrefix, status: 200, body: #"{"event_id":"$answer:fabric.test"}"#)
        transport.answer(.put, pathPrefix: sendPrefix + "m.call.candidates/", status: 200, body: #"{"event_id":"$candidates:fabric.test"}"#)
        transport.hold(.put, under: hangupPrefix)
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "first-call"), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero,
            joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringingRooms == [room] && window.router.validateMenuItem(answer) }
        window.router.perform(.answerCall, sender: answer)
        await open.scene.settle { calls.hasActiveCall && !engine.prepared.isEmpty }
        let prepared = try #require(engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: prepared)
        await transport.waitForRequests(1, .put, prefix: answerPrefix)
        _ = await open.scene.rest()
        await calls.registry.hangUp(in: room)
        await open.scene.settle { !calls.hasActiveCall && heldHangup() != nil }
        guard let hangup = heldHangup() else {
            await open.close()
            return
        }

        // Act
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "second-call"), in: other, age: .unknown(.notReportedByServer), sinceReceipt: .zero,
            joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringingRooms == [other] && window.router.validateMenuItem(decline) }
        window.router.perform(.declineCall, sender: decline)
        await open.scene.settle { calls.coordinator.ringingRooms.isEmpty }
        let ringing = calls.coordinator.ringingRooms
        let panel = calls.coordinator.ringPanel(for: other)
        let callWindow = calls.coordinator.window(for: other)
        let hangupStillOnTheWire = transport.heldKeys.contains(hangup)
        await open.close()

        // Assert
        #expect(hangupStillOnTheWire)
        #expect(ringing.isEmpty)
        #expect(panel == nil)
        #expect(callWindow == nil)
    }
}
