import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// A refused change of the person's settings is said and leaves its document's queue (DC 13.2, C54), composed into the
/// production window: a change no pane follows (Block from a conversation, which follows nothing) is said as a line in
/// the window's health footer, never as an alert, and is taken off the lane, so the next change of the same setting
/// reaches the server; a change a pane follows (the activity line choices) is said at the pane's control, and the footer
/// stays empty. Weaker oracle: the homeserver's answers are scripted, the first `PUT` refused with 403 `M_FORBIDDEN`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RefusedSettingCompositionTests {
    /// The account-data path of the ignore list.
    nonisolated static let listPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/m.ignored_user_list"
    /// The account-data path of Settings' activity lines.
    nonisolated static let activityPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/app.fabric.activity_lines"
    /// The users blocked.
    nonisolated static let ann = try! UserId("@a:fabric.test")
    nonisolated static let ben = try! UserId("@b:fabric.test")
    /// The footer's line of the refused block, with the localized setting name isolated for bidirectional text.
    nonisolated static let line = "Your change to \u{2068}Blocked people\u{2069} wasn't saved"
    /// A 403 refusal.
    nonisolated static let forbidden = #"{"errcode":"M_FORBIDDEN","error":"not allowed"}"#

    /// Blocking Ben is refused while no pane follows it: the footer says so with Details… and a close button, nothing is
    /// put up as an alert, the refused edit leaves the lane, and blocking Ann next reaches the server. Closing the line
    /// takes it away.
    @Test func aRefusalNoPaneFollowsIsALineInTheFooterAndTheNextChangeGoesOut() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.listPath, status: 200, body: #"{"ignored_users":{}}"#)
            scene.transport.answer(.put, Self.listPath, status: 200, body: "{}")
            scene.transport.answerOnce(.put, Self.listPath, status: 403, body: Self.forbidden)
        }
        await open.waitUntilOwned()
        let window = open.window

        // Act
        _ = await open.scene.settled { await open.session.surface.ignoredUsers.ignore(Self.ben, capabilities: .member) }
        await open.scene.settle { window.windowHealth.footer.lines.contains { $0.text == Self.line } }
        let shown = window.windowHealth.footer.lines.first { $0.text == Self.line }
        let leftLane = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) {
            $0.isEmpty
        }
        _ = await open.scene.settled { await open.session.surface.ignoredUsers.ignore(Self.ann, capabilities: .member) }
        await open.scene.settle { open.scene.transport.requests(.put, Self.listPath).count == 2 }
        let puts = open.scene.transport.requests(.put, Self.listPath).count
        if let dismissal = shown?.dismissal {
            open.session.health.dismiss(dismissal)
        }
        await open.scene.settle { !window.windowHealth.footer.lines.contains { $0.text == Self.line } }
        let afterClose = window.windowHealth.footer.lines.map(\.text)
        let alerts = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(shown?.glyph == .attention)
        #expect(shown?.button?.title == "Details…")
        #expect(shown?.dismissal == .changeNotSaved(RefusedChange(setting: .blockedPeople, reason: .notAllowed)))
        #expect(leftLane.isEmpty)
        #expect(puts == 2)
        #expect(!afterClose.contains(Self.line))
        #expect(alerts.isEmpty)
    }

    /// The Activity sheet closes once its change is queued and leaves it unfollowed: the server's refusal of the
    /// conversation's choices is the footer's line, and the refused edit leaves the lane.
    @Test func aChangeTheSheetLeftIsSaidInTheFooter() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let path = "/_matrix/client/v3/user/@me:fabric.test/rooms/!room0:fabric.test/account_data/app.fabric.activity_lines"
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, path, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
            scene.transport.answer(.put, path, status: 403, body: Self.forbidden)
        }
        await open.waitUntilOwned()
        let backend = open.session.surface.activityLines
        let window = open.window
        let line = "Your change to \u{2068}a conversation's activity\u{2069} wasn't saved"

        // Act
        let queued = await open.scene.settled { () async -> Bool in
            guard case .queued(let change) = await backend.set([.joinsAndLeaves: .alwaysHide], in: room, capabilities: .member) else {
                return false
            }
            backend.leave(change)
            return true
        }
        await open.scene.settle { window.windowHealth.footer.lines.contains { $0.text == line } }
        let shown = window.windowHealth.footer.lines.map(\.text)
        let leftLane = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) {
            $0.isEmpty
        }
        await open.close()

        // Assert
        #expect(queued)
        #expect(shown.contains(line))
        #expect(leftLane.isEmpty)
    }

    /// Settings' activity line choice follows its own edit: the server's refusal comes back to the pane as a failure,
    /// the edit leaves the lane, and the footer says nothing of it.
    @Test func aRefusalAPaneFollowsIsSaidThereAndNotInTheFooter() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.activityPath, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
            scene.transport.answer(.put, Self.activityPath, status: 403, body: Self.forbidden)
        }
        await open.waitUntilOwned()
        let backend = open.session.surface.activityLines

        // Act
        let end: CommandEnd? = await open.scene.settled {
            guard case .queued(let change) = await backend.set(.joinsAndLeaves, to: .hide, capabilities: .member) else {
                return nil
            }
            return await backend.follow(change)
        }
        let leftLane = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) {
            $0.isEmpty
        }
        let refusals = open.session.health.tiers.lines.filter { if case .changeNotSaved = $0 { true } else { false } }
        await open.close()

        // Assert
        guard case .failed? = end else {
            Issue.record("the pane's change ended \(String(describing: end))")
            return
        }
        #expect(leftLane.isEmpty)
        #expect(refusals.isEmpty)
    }
}
