import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestTime
import FabricTestViews
import Synchronization
import Testing

@testable import FabricUI

/// The live Add People results preserve identity, progress and independent retry inside a short parent.
@MainActor
struct InviteResultsViewportTests {
    @Test func editingKeepsTheFieldSteadyAndShowsThePersonReturnWillChoose() throws {
        let gateways = ScriptedRoomGateways()
        let model = InviteModel(room: try RoomId("!gallery:example.org"), inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let form = InviteSheetController(model: model, title: InviteTitle(name: "Print workshop", glyph: .lock, address: "#sunday:example.org")) {}
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 480), styleMask: .titled, backing: .buffered, defer: true)
        parent.isReleasedWhenClosed = false
        let window = SheetWindow(fitting: form)
        window.isReleasedWhenClosed = false
        defer { window.close(); parent.close() }
        window.centeredSize = window.frame.size
        window.beginCentered(on: parent, orderFront: false)
        window.layoutIfNeeded()
        let picker = try #require(form.picker)
        let field = picker.field.input
        let initial = window.convertToScreen(field.convert(field.bounds, to: nil))
        let original = window.frame
        let people = try (1...8).map { i in
            PersonSuggestion(user: try UserId("@guest\(i):example.org"), name: "Guest \(i)", showsUserID: true)
        }
        form.prefill([], typing: "g", suggestions: people)
        window.layoutIfNeeded()
        #expect(window.frame == original)
        #expect(window.convertToScreen(field.convert(field.bounds, to: nil)) == initial)
        #expect(picker.panel.moveHighlight(-1))
        window.layoutIfNeeded()
        let chosen = try #require(picker.panel.rows.last)
        #expect(chosen.visibleRect.contains(chosen.bounds))
        #expect(field.visibleRect.contains(field.bounds))
        #expect(picker.panel.current?.user == people.last?.user)
        #expect(picker.panel.moveHighlight(1))
        let first = try #require(picker.panel.rows.first)
        #expect(first.visibleRect.contains(first.bounds))
        #expect(gateways.asked.isEmpty)
    }

    /// The 14-person fixture scrolls to the last retry, which re-invites just that person.
    @Test func lastRetryRemainsReachableAndOnlyRetriesItsPerson() async throws {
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

        model.invite(people.map(\.rawValue).joined(separator: ", "))
        await model.awaitHeld(at: hold)
        DirectoryPointerTests.apply(editor, in: window)
        let viewport = try #require(editor.sheet?.body.arrangedSubviews.first as? AppKitFormViewport)
        let pending = editor.resultRows
        let busy = TestViews.all(SlackSpinnerView.self, in: viewport)
        let queueLabels = TestViews.all(NSTextField.self, in: viewport).filter { $0.stringValue == FormsCopy.invitationQueued }
        let pendingDone = try #require(editor.sheet?.buttons.last)
        let pendingDoneEnabled = pendingDone.isEnabled
        hold.open()
        await model.settled()
        DirectoryPointerTests.apply(editor, in: window)
        let final = try #require(editor.resultRows.last)
        let retry = try #require(TestViews.all(FormButton.self, in: final).first { $0.title == FormsCopy.tryAgain })
        _ = retry.scrollToVisible(retry.bounds)
        let reachable = viewport.contentView.bounds.contains(retry.convert(retry.bounds, to: viewport.contentView))
        let settledDone = editor.sheet?.buttons.last
        let firstResult = editor.resultRows.first
        retry.performClick(nil)
        await model.settled()
        DirectoryPointerTests.apply(editor, in: window)

        #expect(pending.count == 14 && busy.count == 1 && queueLabels.count == 13)
        #expect(!pendingDoneEnabled && settledDone === pendingDone && settledDone?.isEnabled == true)
        #expect(editor.preferredContentSize.height <= 384)
        #expect(reachable)
        #expect(editor.resultRows.map { $0.accessibilityLabel() } == people.map(\.rawValue))
        #expect(editor.resultRows.first === firstResult)
        #expect(TestViews.all(FormButton.self, in: viewport).filter { $0.title == FormsCopy.tryAgain }.count == 1)
        #expect(attempted.withLock { $0 } == people + [last])
    }
}
