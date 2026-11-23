import AppKit
import FabricCore
import FabricPresentation
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// A finished read that lists no session says so and offers Refresh, rather than looking like a load that never ends
/// (C-332).
@MainActor
struct SessionsEmptyListTests {
    /// The empty answer leaves the model idle with an empty list, which the view draws as its own sentence and Refresh,
    /// never as loading. SwiftUI's text is not reachable through Accessibility in an offscreen test, so the view's
    /// choice is read through `SessionsView.emptyCard(for:)`, which its card draws.
    @Test func anEmptyListSaysSoAndOffersRefresh() async {
        // Arrange
        let time = ManualTimeSource().timeSource
        let model = SessionsModel(manager: ScriptedDeviceManager(listing: .listed([])), stages: UIAStageModel(time: time), time: time)

        // Act
        model.load()
        await model.settled()
        let empty = SessionsView.emptyCard(for: [])

        // Assert
        #expect(model.state.listing == .listed([]) && model.state.activity == .idle, "\(model.state)")
        #expect(empty?.sentence == SessionsCopy.noSessions && empty?.action == SessionsCopy.refresh)
    }
}
