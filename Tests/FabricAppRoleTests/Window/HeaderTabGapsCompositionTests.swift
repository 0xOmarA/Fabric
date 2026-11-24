import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation's tab row is spaced evenly by what each tab shows (the lead's finding of 2026-11-24 from a real
/// window at 1200 x 800: the gap between Pins and Files was about twice the gap between Threads and Pins, because Pins
/// always kept room for a count it did not show). With no pin, with one pin, and at the smallest window, where the
/// labels fold to their symbols, every gap between two tabs is the same within the one point a whole-point origin takes.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeaderTabGapsCompositionTests {
    /// A window and its pins.
    enum Case: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Nothing pinned, at 1200 x 800.
        case noPin
        /// One pinned message, at 1200 x 800: Pins shows "1".
        case onePin
        /// One pinned message at the smallest window.
        case smallest

        var testDescription: String { rawValue }
    }

    /// The gaps between the shown tabs of `header`, leading to trailing, in points.
    static func gaps(in header: ConversationHeaderView) -> [CGFloat] {
        let frames = header.tabs.filter { !$0.isHidden }.map(\.frame).sorted { $0.minX < $1.minX }
        return zip(frames, frames.dropFirst()).map { $1.minX - $0.maxX }
    }

    /// Each case's tab row has four tabs and equal gaps between them.
    @Test(arguments: Case.allCases)
    func tabGapsAreEven(_ shown: Case) async throws {
        // Arrange
        let pinned = shown == .noPin ? [] : [PinsTabCompositionTests.pins(#"["$a:fabric.test"]"#)]
        let open = try await PinsTabCompositionTests.launch(state: [PinsTabCompositionTests.moderator] + pinned)
        let window = try #require(open.window.window)
        let header = open.window.header
        await open.scene.settle { open.window.header.shows(.files) && (shown == .noPin || header.pinCount == 1) }

        // Act
        window.setContentSize(shown == .smallest ? ShellWindow.minimumSize : NSSize(width: 1200, height: 800))
        window.contentView?.layoutSubtreeIfNeeded()
        let gaps = Self.gaps(in: header)
        let count = header.pinCount
        await open.close()

        // Assert
        #expect(gaps.count == 3, "\(gaps)")
        #expect((gaps.max() ?? 0) - (gaps.min() ?? 0) <= 1, "\(shown): gaps \(gaps), pin count \(String(describing: count))")
        #expect(shown == .noPin ? (count ?? 0) == 0 : count == 1)
    }
}
