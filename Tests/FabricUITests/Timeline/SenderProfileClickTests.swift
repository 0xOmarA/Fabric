import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A click on a message's sender picture or name opens their profile (DESIGN.md 3.13.3, Slack's message header), as a
/// pill of them does. The click takes the route AppKit gives a click in a window: the window's own hit test at the
/// point, then mouse-down and mouse-up on the view it returns. A test window is never ordered in (docs/TESTING.md 2), so the events cannot travel through
/// `NSApp.sendEvent` here; the real app's row B24 sends them so.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SenderProfileClickTests {
    /// Bob's messages, the second a continuation of the first.
    static func messages() -> [ListsMessage] {
        [
            ListsMessage("$b0", in: LinkPreviewTimelineTests.room, from: ListsStore.bob, body: "first from bob", at: 1_700_000_100_000),
            ListsMessage("$b1", in: LinkPreviewTimelineTests.room, from: ListsStore.bob, body: "second from bob", at: 1_700_000_101_000),
        ]
    }

    /// A press on the picture, then one on the name, of the run's first row each reach the row's target and open Bob's
    /// profile; the pointer shows the pointing hand over both; the continuation row has neither target.
    @Test func clickOnThePictureOrTheNameOpensTheSendersProfile() async throws {
        let scene = try await PreviewScene.make(Self.messages())
        scene.window.layout()
        let first = try #require(Self.row(of: "$b0", in: scene))
        let second = try #require(Self.row(of: "$b1", in: scene))
        let window = scene.window.window

        let picture = try Self.click(first.senderPictureTarget, in: window)
        let name = try Self.click(first.senderNameTarget, in: window)
        let shapes = [first.senderPictureTarget, first.senderNameTarget].map { target in
            target.cursor(at: target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil))
        }
        let opened = scene.window.actions.opened
        let continuation = (second.senderPictureTarget.isHidden, second.senderNameTarget.isHidden)
        scene.close()

        #expect(picture === first.senderPictureTarget, "the press on the picture reached \(String(describing: picture))")
        #expect(name === first.senderNameTarget, "the press on the name reached \(String(describing: name))")
        #expect(opened == [.mention(.user(ListsStore.bob)), .mention(.user(ListsStore.bob))])
        #expect(shapes == [.pointingHand, .pointingHand])
        #expect(continuation == (true, true))
    }

    @Test func myOwnBylineOpensOnClickAndLeavesMyReadingAloneOnHover() async throws {
        let own = ListsMessage("$own", in: LinkPreviewTimelineTests.room, from: ListsStore.me, body: "My update", at: 1_700_000_105_000)
        let scene = try await PreviewScene.make(Self.messages() + [own])
        defer { scene.close() }
        scene.window.layout()
        let mine = try #require(Self.row(of: "$own", in: scene))
        let other = try #require(Self.row(of: "$b0", in: scene))
        let preview = TimelineHoverPreview.shared
        defer { preview.close() }
        for target in [mine.senderNameTarget, mine.senderPictureTarget] {
            target.onRest?(target, target.sender, .zero)
            #expect(preview.owner !== target)
            _ = try Self.click(target, in: scene.window.window)
        }
        #expect(scene.window.actions.opened == [.mention(.user(ListsStore.me)), .mention(.user(ListsStore.me))])
        let name = other.senderNameTarget
        name.onRest?(name, name.sender, .zero)
        #expect(preview.owner === name)
    }

    /// The message's Show Profile action opens the sender's profile, after the action has answered, on every row of
    /// theirs, a continuation too. The action's work is enqueued on the main actor after its answer, so a task the test
    /// enqueues then runs after it.
    @Test func showProfileActionOpensTheSendersProfile() async throws {
        let scene = try await PreviewScene.make(Self.messages())
        scene.window.layout()
        let second = try #require(Self.row(of: "$b1", in: scene))
        let action = try #require(second.accessibilityCustomActions()?.first { $0.name == "Show Profile" })

        let answered = action.handler?() ?? false
        let before = scene.window.actions.opened
        await Task { @MainActor in }.value
        let opened = scene.window.actions.opened
        scene.close()

        #expect(answered)
        #expect(before.isEmpty)
        #expect(opened == [.mention(.user(ListsStore.bob))])
    }

    static func row(of event: String, in scene: PreviewScene) -> TimelineRowView? {
        guard let id = try? EventId(event) else {
            return nil
        }
        return scene.window.rowViews().values.first { $0.item?.id == .item(.event(id)) }
    }

    /// A left click at the centre of `target` as AppKit routes it in `window`: the window's hit test there, then
    /// mouse-down and mouse-up on the view it returns. Returns that view. The press goes only to a sender's click
    /// target: the table's own mouse-down tracks the mouse until a real mouse-up, which never comes to a test.
    static func click(_ target: NSView, in window: NSWindow) throws -> NSView? {
        let centre = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let down = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: centre, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        let up = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: centre, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 0))
        let hit = window.contentView?.hitTest(down.locationInWindow)
        if let target = hit as? SenderTargetView {
            target.mouseDown(with: down)
            target.mouseUp(with: up)
        }
        return hit
    }
}
