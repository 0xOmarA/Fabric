import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// DESIGN.md 3.32.4's headings over the production window: the conversation's name in the channel header, the right
/// card's title (the thread card's "Thread", the profile panel's "Profile"), the search results' title and a sheet's
/// title read as headings, so VoiceOver's heading keys move from card to card.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeadingsCompositionTests {
    /// With a conversation shown and its thread open, the window's headings are the conversation's name and the thread
    /// card's title; with search's results shown, their title is one too; with a person's profile in the right card,
    /// the panel's title; and File › New Room's sheet reads its title as one.
    @Test func cardTitlesAreHeadings() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        let window = open.window

        // Act
        window.window?.layoutIfNeeded()
        let conversationAndThread = HeadingCheck.headings(in: window.window)
        window.closeThread()
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil }
        window.window?.layoutIfNeeded()
        let profile = HeadingCheck.headings(in: window.window)
        let search = try #require(window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { if case .shown = search.page.model.state { true } else { false } }
        window.window?.layoutIfNeeded()
        let results = HeadingCheck.headings(in: window.window)
        _ = await RoomFormsCompositionTests.form(in: open) { $0.perform(.newRoom) }
        _ = await open.scene.rest()
        let sheet = window.form?.window
        sheet?.layoutIfNeeded()
        let sheetHeadings = HeadingCheck.headings(in: sheet)
        await open.close()

        // Assert
        #expect(conversationAndThread.contains("Room 0"), "\(conversationAndThread)")
        #expect(conversationAndThread.contains(L10n.threadCardTitle()), "\(conversationAndThread)")
        #expect(profile.contains(L10n.detailsProfile()), "\(profile)")
        #expect(results.contains { $0.contains("message") }, "\(results)")
        #expect(sheet != nil)
        #expect(sheetHeadings.count == 1 && sheetHeadings.allSatisfy { !$0.isEmpty }, "\(sheetHeadings)")
    }

    /// The check fails when a title is not a heading: the thread card's title read as static text drops out of the
    /// headings it finds, and the conversation's name stays.
    @Test func headingCheckFailsOnATitleThatIsNotAHeading() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        let window = open.window
        window.window?.layoutIfNeeded()
        let before = HeadingCheck.headings(in: window.window)

        // Act
        window.threadCard.header.title.setVoiceOverRole(.staticText)
        let after = HeadingCheck.headings(in: window.window)
        window.threadCard.header.title.setVoiceOverHeading()
        await open.close()

        // Assert
        #expect(before.contains(L10n.threadCardTitle()), "\(before)")
        #expect(!after.contains(L10n.threadCardTitle()), "\(after)")
        #expect(after.contains("Room 0"), "\(after)")
    }
}

/// Reads the headings VoiceOver's heading keys move between in a window.
@MainActor
enum HeadingCheck {
    /// The words of every heading element of `window` that shows, in tree order: its label, else its value.
    static func headings(in window: NSWindow?) -> [String] {
        VoiceOverSweep.elements(of: window).filter { $0.accessibilityRole() == VoiceOverHeading.role }.map { element in
            let label = element.accessibilityLabel().map(AccessibilityAudit.normalised) ?? ""
            let value = (element.accessibilityValue() as? String).map(AccessibilityAudit.normalised) ?? ""
            return label.isEmpty ? value : label
        }
    }
}
