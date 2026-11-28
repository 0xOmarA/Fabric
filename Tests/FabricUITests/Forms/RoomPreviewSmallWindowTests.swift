import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// UNSTABLE-5 (V1N-8): a room preview's Join stays inside a small window. The composition test that held it rested on
/// the directory's requests and was deleted as unstable (2026-11-27); this one gives the page its preview from a source
/// that answers at once, so nothing waits on the wire.
///
/// Breakage (before V1N-8's fix): the preview was a 640 × 560 pt sheet that hung 120 pt below a 760 × 480 pt window,
/// its Join out of reach.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomPreviewSmallWindowTests {
    /// A public room with a long name and topic, previewed in the whole of a 760 × 480 pt window as the conversation card
    /// places it, its Join handled as the window handles it: Join is shown, drawn whole and inside the window.
    @Test func joinIsDrawnWholeInsideASmallWindow() async throws {
        // Arrange
        let room = try RoomId("!plans:example.org")
        let model = RoomPreviewModel(source: AnsweredPreview(room: room), time: ManualTimeSource().timeSource)
        let page = RoomPreviewPageController(model: model, photos: nil, offers: RoomPreviewOffers(mayJoin: true, mayKnock: true))
        page.join = { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        page.view.frame = content.bounds
        page.view.autoresizingMask = [.width, .height]
        content.addSubview(page.view)
        model.open(.room(room), via: [])
        await Self.until {
            if case .showing = model.state { true } else { false }
        }

        // Act
        content.layoutSubtreeIfNeeded()
        let join = page.actionButton
        let frame = join.convert(join.bounds, to: content)
        let visible = join.visibleRect
        let shown = !join.isHiddenOrHasHiddenAncestor
        let size = content.frame.size
        window.close()

        // Assert
        #expect(size == NSSize(width: 760, height: 480), "\(size)")
        #expect(shown)
        #expect(join.bounds.width > 0 && join.bounds.height > 0, "\(join.bounds)")
        #expect(content.bounds.contains(frame), "Join at \(frame) in \(content.bounds)")
        #expect(visible.size == join.bounds.size, "Join shows \(visible) of \(join.bounds)")
    }

    /// Waits, woken by the model's observations, until `done` holds.
    static func until(_ done: @escaping @MainActor () -> Bool) async {
        while !done() {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = done()
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

/// A preview source that answers at once with one public room that may not be read before joining.
private struct AnsweredPreview: RoomPreviewing {
    /// The room.
    let room: RoomId

    /// The room's summary, its name and topic long enough to wrap.
    func summary(of target: RoomOrAlias, via: [ServerName]) async throws(NetworkFailure) -> RoomPreviewSummary {
        RoomPreviewSummary(
            id: room, name: UserText("Quarterly planning for the whole design and research group, every studio"),
            topic: UserText(String(repeating: "Where the studios plan the quarter's work together and share what they learn. ", count: 6)),
            alias: nil, joinedMembers: 48, worldReadable: false, guestsCanJoin: false, avatar: nil, joinRule: .public, allowedRooms: [],
            roomType: nil, roomVersion: "11", membership: nil)
    }

    /// Never asked: the room may not be read before joining.
    func peek(_ room: RoomId) async throws(NetworkFailure) -> RoomPeek {
        RoomPeek(events: [], state: [], end: nil)
    }

    /// Never asked: the room is not peeked.
    func peekNext(_ room: RoomId, from token: String) async throws(NetworkFailure) -> RoomPeek {
        RoomPeek(events: [], state: [], end: nil)
    }
}
