import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// An in-room verification shown as one quiet line through the app as it ships (DESIGN.md 3.14.7, C46; row D3's defect
/// 3): Bob is a nio device with EI's driver, as row D3 builds its people, who verifies Alice in their encrypted direct
/// chat, each step an `m.reference` to his request, encrypted by nio. The window is read where a person meets the
/// conversation: its transcript's rows, the text each row says, and the direct chat's line in the room list.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VerificationLineCapabilityTests {
    /// Bob asks Alice to verify in their direct chat and the two compare emoji to the end. While the request is open the
    /// transcript holds one line, "Bob wants to verify", and the list's preview says the same, never the request's
    /// fallback body; once the sheet ends verified, that one line says "You verified Bob" with the seal and so does the
    /// preview, and none of Bob's ready, start, key, MAC and done events after it has a row of its own, unsupported or not.
    @Test func aVerificationInTheDirectChatIsOneLineThatEndsYouVerifiedThem() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let identity = try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob", encryption: .encrypted, members: [alice])
            try await scenario.server.markDirect(room, with: bob.user, for: alice)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            try await app.open(room)
            try await app.send("Hello Bob")
            try await app.settle("the first message placed") { (try? app.shownMessages().contains { $0.text == "Hello Bob" }) == true }
            let mac = try app.device
            try #require(try await bob.track(alice.userID).contains(mac))
            let window = try app.window

            // Act
            let flow = try await RoomSas.request(from: bob, to: alice.userID, in: room)
            let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
            try await app.settle("the request's line") { Self.lines(in: window, of: flow.id).count == 1 }
            let openLines = Self.lines(in: window, of: flow.id)
            let openPreview = Self.preview(of: room, in: session)
            await app.press(.accept, on: sheet)
            let bobNumbers = try await flow.exchangeKeys(appDevice: mac, settling: app)
            try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
            guard case .comparing(let comparison) = sheet.state.step else {
                Issue.record("the sheet left the comparison: \(sheet.state.step)")
                return
            }
            await app.press(.confirmSas, on: sheet)
            _ = try await flow.take("m.key.verification.mac", settling: app)
            try await flow.sendMacAndDone(
                [("ed25519:\(bob.device.rawValue)", try await bob.deviceKey()), ("ed25519:\(identity.master)", identity.master)], appDevice: mac)
            try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
            try await app.settle("the request's line to say Bob was verified") {
                Self.lines(in: window, of: flow.id).first.map { $0.line.outcome == .verified } == true
            }
            let doneLines = Self.lines(in: window, of: flow.id)
            let bobsRows = Self.rows(after: flow.id, from: bob.user, in: window)
            let unsupported = window.timeline.displayed.filter { if case .unsupported = $0.content { true } else { false } }
            let donePreview = Self.preview(of: room, in: session)

            // Assert
            #expect(comparison.numbers == bobNumbers)
            #expect(openLines.map(\.text) == [L10n.verificationRequestUser(requester: openLines.first?.line.peer ?? UserText(""))])
            #expect(openLines.first?.line.direction == .incoming)
            #expect(openPreview == openLines.first?.text)
            #expect(doneLines.count == 1)
            #expect(doneLines.first?.text == doneLines.first.map { L10n.verificationLineVerified(name: $0.line.peer) })
            #expect(doneLines.first.map { VerificationLineText.symbol(of: $0.line) } == .checkmarkSealFill)
            #expect(unsupported.isEmpty)
            #expect(bobsRows.isEmpty)
            #expect(donePreview == doneLines.first?.text)
            #expect(!(donePreview ?? "").contains("is asking to verify"))
        }
    }

    /// Bob asks Alice to verify and cancels before she answers: the request's one line says Bob cancelled the
    /// verification, his cancel has no row, and the list's preview says the same.
    @Test func aRequestTheOtherPersonCancelsEndsAsOneCancelledLine() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob", encryption: .encrypted, members: [alice])
            try await scenario.server.markDirect(room, with: bob.user, for: alice)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            try await app.open(room)
            try #require(try await bob.track(alice.userID).contains(try app.device))
            let window = try app.window
            let flow = try await RoomSas.request(from: bob, to: alice.userID, in: room)
            try await app.settle("the request's line") { Self.lines(in: window, of: flow.id).count == 1 }

            // Act
            try await flow.cancel(code: "m.user")
            try await app.settle("the request's line to say Bob cancelled") {
                Self.lines(in: window, of: flow.id).first.map { $0.line.outcome == .cancelledByThem } == true
            }
            let lines = Self.lines(in: window, of: flow.id)
            let bobsRows = Self.rows(after: flow.id, from: bob.user, in: window)
            let unsupported = window.timeline.displayed.filter { if case .unsupported = $0.content { true } else { false } }

            // Assert
            #expect(lines.count == 1)
            #expect(lines.first?.text == lines.first.map { L10n.verificationLineCancelledByThem(name: $0.line.peer) })
            #expect(unsupported.isEmpty)
            #expect(bobsRows.isEmpty)
            #expect(Self.preview(of: room, in: session) == lines.first?.text)
        }
    }

    /// One verification request row the transcript shows, with the sentence the row says.
    struct ShownLine: Equatable {
        /// The row's item ID.
        let id: TimelineRowID
        /// The line it carries.
        let line: VerificationRequestLine
        /// What the row says.
        let text: String
    }

    /// The transcript's rows of the request `event`.
    static func lines(in window: MainWindowController, of event: EventId) -> [ShownLine] {
        window.timeline.displayed.compactMap { item in
            guard case .verificationRequest(let header, let line) = item.content, header.event == event else {
                return nil
            }
            return ShownLine(id: item.id, line: line, text: TimelineText.compactSummary(of: item.content) ?? "")
        }
    }

    /// The rows of `sender` after the request `event`'s row: the flow's other events would be the only ones.
    static func rows(after event: EventId, from sender: UserId, in window: MainWindowController) -> [TimelineItem] {
        let items = window.timeline.displayed
        guard let request = items.firstIndex(where: { TimelineRowHeader.header(of: $0.content)?.event == event }) else {
            return []
        }
        return items[(request + 1)...].filter { TimelineRowHeader.header(of: $0.content)?.sender == sender }
    }

    /// The second line the room list shows for `room`.
    static func preview(of room: RoomId, in session: AccountSession) -> String? {
        session.listModel.content.items.first { $0.id == room }.map { RoomListText.preview($0.preview) }
    }
}
