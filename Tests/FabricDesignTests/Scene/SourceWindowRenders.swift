import AppKit
import FabricAppRole
import FabricCore
import FabricTestTime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A message's View Source window as it draws (C-43: no scene showed it), light and dark at its 560 by 480 size: the
/// event's JSON, and the read that failed with Try Again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SourceWindowRenders {
    /// The event a render shows: a short text message, its keys in the server's order.
    static let source = """
        {"content":{"body":"The plan for Thursday is in the doc.","msgtype":"m.text"},"event_id":"$source1:fabric.test",\
        "origin_server_ts":1764316800000,"room_id":"!room0:fabric.test","sender":"@alice:fabric.test","type":"m.room.message",\
        "unsigned":{"age":1200}}
        """

    /// The window titled for its event, holding the stored JSON as it was read, and, when the read failed, the sentence
    /// with Try Again. Mistake: the window drawn empty, or with the reading line once the read ended.
    @Test func viewSourceRendersTheSourceAndAFailedReadInBothAppearances() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "source-window")
        let account = try AccountKey("0123456789abcdef0123456789abcdef")

        // Act
        let run = try await DesignScene.run { scene in
            var outputs: [RenderOutput] = []
            var texts: [String] = []
            for (state, reading) in [("source", EventSourceReading.source(Self.source)), ("unreadable", .unreadable)] {
                let controller = SourceWindowController(event: "$source1:fabric.test", account: account, time: ManualTimeSource().timeSource)
                let window = try #require(controller.window)
                controller.show(reading)
                texts.append(controller.text)
                for appearance in RenderSet.a.appearances {
                    await scene.operate("source.appearance") {
                        window.appearance = NSAppearance(named: RenderAppearance.name(for: appearance, contrast: .standard))
                        window.contentView?.layoutSubtreeIfNeeded()
                    }
                    let key = try RenderKey(surface: "view-source", state: state, appearance: appearance, size: DesignSize(width: 560, height: 480))
                    outputs.append(try await scene.render(RenderRequest(key: key), of: window, into: folder))
                }
                window.close()
            }
            return (outputs, texts)
        }

        // Assert
        let (outputs, texts) = run.value
        #expect(outputs.count == 4)
        #expect(texts.first == Self.source)
        #expect(texts.last?.isEmpty == false && texts.last != texts.first)
    }
}
