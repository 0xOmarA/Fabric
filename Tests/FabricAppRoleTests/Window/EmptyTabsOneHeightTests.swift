import AppKit
import FabricAppRole
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A conversation with nothing pinned and no file: its Pins and Files tabs say so at the same height, where Slack's empty
/// Pins tab says it (`states/071`, 26% of the way down the tab). Fails if Files measures its own state below its
/// segment row: on develop 5fda6f7a4a its title stood 183 pt lower than Pins' at 1200 x 800 and 107 pt lower at 760 x 480.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EmptyTabsOneHeightTests {
    /// The top of `tab`'s empty state title in the window, once its empty state shows.
    static func titleTop(of tab: String, in open: OpenWindow) async throws -> CGFloat? {
        try PinsTabCompositionTests.press(tab, in: open.window)
        let state: () -> TextStateView? = {
            switch tab {
            case L10n.headerTabPins(): open.window.pinsTab?.stateView as? TextStateView
            default: open.window.filesTab?.stateView as? TextStateView
            }
        }
        await open.scene.settle { state()?.titleLabel != nil }
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        return state()?.titleLabel.map { $0.convert($0.bounds, to: nil).maxY }
    }

    /// At 1200 x 800 and at 760 x 480, Pins' and Files' empty titles stand at the same height.
    @Test(arguments: [NSSize(width: 1200, height: 800), NSSize(width: 760, height: 480)])
    func pinsAndFilesSayTheyAreEmptyAtOneHeight(size: NSSize) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: size)

        // Act
        let pins = try await Self.titleTop(of: L10n.headerTabPins(), in: open)
        let files = try await Self.titleTop(of: L10n.headerTabFiles(), in: open)
        await open.close()

        // Assert
        let pinsTop = try #require(pins)
        let filesTop = try #require(files)
        #expect(abs(pinsTop - filesTop) < 1, "Pins' title at \(pinsTop), Files' at \(filesTop)")
    }
}
