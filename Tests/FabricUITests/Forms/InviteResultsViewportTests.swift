import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// The live Add People results preserve identity, progress and independent retry inside a short parent.
@MainActor
struct InviteResultsViewportTests {
    /// The 14-person fixture scrolls to the last retry, which re-invites just that person.
    @Test func lastRetryRemainsReachableAndOnlyRetriesItsPerson() async throws {
        // Arrange
        let people = try (1...14).map { try UserId("@visitor\($0):example.org") }
        let first = try #require(people.first)
        let last = try #require(people.last)
        let failing = Set(people.suffix(2))
        let hold = Gate()
        let attempted = Mutex<[UserId]>([])
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            let prior = attempted.withLock { calls in
                let prior = calls.contains(user)
                calls.append(user)
                return prior
            }
            if user == first { await hold.wait() }
            return failing.contains(user) && !prior ? .failed(.storage) : .invited
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: try RoomId("!visitors:example.org"), inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let editor = InviteSheetController(model: model, title: nil) {}
        editor.resultParentHeight = 480
        let window = DirectoryPointerTests.window(for: editor)
        defer {
            hold.open()
            window.close()
        }

        // Act
        model.invite(people.map(\.rawValue).joined(separator: ", "))
        await model.awaitHeld(at: hold)
        DirectoryPointerTests.apply(editor, in: window)
        let viewport = try #require(editor.sheet?.body.arrangedSubviews.first as? AppKitFormResultsViewport)
        let pending = editor.resultRows
        let busy = DirectoryPointerTests.views(of: SlackSpinnerView.self, in: viewport)
        let queueLabels = DirectoryPointerTests.views(of: NSTextField.self, in: viewport).filter { $0.stringValue == FormsCopy.invitationQueued }
        let pendingDone = try #require(editor.sheet?.buttons.last)
        let pendingDoneEnabled = pendingDone.isEnabled
        hold.open()
        await model.settled()
        DirectoryPointerTests.apply(editor, in: window)
        let final = try #require(editor.resultRows.last)
        let retry = try #require(DirectoryPointerTests.views(of: FormButton.self, in: final).first { $0.title == FormsCopy.tryAgain })
        _ = retry.scrollToVisible(retry.bounds)
        let reachable = viewport.contentView.bounds.contains(retry.convert(retry.bounds, to: viewport.contentView))
        let settledDone = editor.sheet?.buttons.last
        let firstResult = editor.resultRows.first
        retry.performClick(nil)
        await model.settled()
        DirectoryPointerTests.apply(editor, in: window)

        // Assert
        #expect(pending.count == 14 && busy.count == 1 && queueLabels.count == 13)
        #expect(!pendingDoneEnabled && settledDone === pendingDone && settledDone?.isEnabled == true)
        #expect(editor.preferredContentSize.height <= 384)
        #expect(reachable)
        #expect(editor.resultRows.map { $0.accessibilityLabel() } == people.map(\.rawValue))
        #expect(editor.resultRows.first === firstResult)
        #expect(DirectoryPointerTests.views(of: FormButton.self, in: viewport).filter { $0.title == FormsCopy.tryAgain }.count == 1)
        #expect(attempted.withLock { $0 } == people + [last])
    }
}
