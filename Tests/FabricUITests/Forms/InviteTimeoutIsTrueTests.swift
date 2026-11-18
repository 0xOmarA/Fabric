import AppKit
import FabricCore
import FabricPresentation
import FabricTestTime
@testable import FabricUI
import Testing

/// Add People after an invitation the server has not answered in time (the third audit's finding beside RP1): that
/// invitation is still queued and may still arrive, so its row says so and offers no Try Again, and Try Again on a
/// failed row invites only the people whose invitation failed. One press invites once. The sheet is the one the window
/// shows, laid out in a window that is never shown.
@MainActor
@Suite(.serialized)
struct InviteTimeoutIsTrueTests {
    /// The room invited to.
    nonisolated static let room = try! RoomId("!room:example.org")

    @Test func anInvitationNotAnsweredInTimeIsNotSentAgain() async throws {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            if user.rawValue == "@ava:example.org" {
                await release.wait()
                return .invited
            }
            return .failed(.storage)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: time.timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) {}
        let window = NSWindow(contentViewController: sheet)
        let ava = try UserId("@ava:example.org")
        let carol = try UserId("@carol:example.org")
        sheet.prefill([PersonToken(user: ava, name: "Ava"), PersonToken(user: carol, name: "Carol")])
        sheet.add()
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: InviteModel.limit)
        release.open()
        await model.settled()
        Self.apply(sheet)
        let rows = Self.rows(in: sheet.view)
        sheet.retryPressed()
        await model.settled()
        window.close()

        // Assert
        let avaRow = try #require(rows.first { $0.words.contains("Ava") })
        let carolRow = try #require(rows.first { $0.words.contains("Carol") })
        #expect(avaRow.words.contains(FormsCopy.inviteStillOnItsWay), "\(avaRow.words)")
        #expect(!avaRow.words.contains(FormsCopy.tryAgain), "\(avaRow.words)")
        #expect(carolRow.words.contains(FormsCopy.tryAgain), "\(carolRow.words)")
        #expect(gateways.asked == ["invite @ava:example.org", "invite @carol:example.org", "invite @carol:example.org"], "\(gateways.asked)")
    }

    /// Runs the controller's constraint pass and lays it out.
    static func apply(_ controller: NSViewController) {
        controller.view.needsUpdateConstraints = true
        controller.view.layoutSubtreeIfNeeded()
    }

    /// Each result row's labels and button titles, in order.
    static func rows(in root: NSView) -> [(words: [String], view: NSView)] {
        var rows: [(words: [String], view: NSView)] = []
        func words(_ view: NSView) -> [String] {
            var found: [String] = []
            if let field = view as? NSTextField, !field.isEditable, !field.stringValue.isEmpty {
                found.append(field.stringValue)
            } else if let button = view as? NSButton, !button.title.isEmpty {
                found.append(button.title)
            }
            return found + view.subviews.flatMap(words)
        }
        func walk(_ view: NSView) {
            if String(describing: type(of: view)) == "InviteResultRow" {
                rows.append((words(view), view))
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return rows
    }
}
