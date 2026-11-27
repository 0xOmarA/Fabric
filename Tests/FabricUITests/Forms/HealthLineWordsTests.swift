import AppKit
import FabricPresentation
import FabricUI
import Foundation
import Testing

/// The foot's history sync line while its share changes (LEAD-3: one read of the window held no sync line at all, the
/// next one had it, as the footer built a new row for every new share). Each test names the mistake it fails on.
@MainActor
@Suite
struct HealthLineWordsTests {
    /// The line the foot shows at `percent`, as `HealthLine.historySync` writes it.
    static func sync(_ percent: Int) -> HealthLine {
        let words = "Syncing history \(percent)%"
        return HealthLine(glyph: .syncing, text: words, button: (words, .fix(.showSettings(.sync))), pinned: true)
    }

    /// Banner actions that do nothing.
    struct Silent: BannerActions {
        /// Does nothing.
        func perform(_ button: BannerButton) {}
    }

    /// Mistake: a new row (a new Accessibility element) for every new share, so VoiceOver resting on the line loses its
    /// place; or the kept row still saying the old share, aloud or on screen; or another line (another action) taking
    /// the sync line's row.
    @Test func theSyncLineStaysOneElementWhileItsShareChanges() throws {
        // Arrange
        let footer = HealthLinesView(actions: Silent())
        footer.frame = CGRect(x: 0, y: 0, width: 260, height: 300)
        let other = HealthLine(glyph: .syncing, text: "Syncing history 42%", button: ("Syncing history 42%", .fix(.showSettings(.notifications))), pinned: true)

        // Act
        footer.show([Self.sync(41)])
        let first = try #require(footer.rows.first)
        footer.show([Self.sync(42)])
        let second = try #require(footer.rows.first)
        let words = (spoken: second.accessibilityLabel(), button: second.button?.title, label: second.label.stringValue)
        footer.show([other])
        let third = try #require(footer.rows.first)

        // Assert
        #expect(first === second, "a new row for the new share")
        #expect(words.spoken == "Syncing history 42%" && words.button == "Syncing history 42%" && words.label == "Syncing history 42%", "\(words)")
        #expect(third !== second, "a line with another action took the sync line's row")
    }
}
