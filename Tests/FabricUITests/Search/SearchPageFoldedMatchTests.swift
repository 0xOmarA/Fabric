import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import Foundation
import Testing

/// A result whose matched word lies in the part of its message folded behind Show More (the owner's report 10 of
/// 2026-11-22: an empty highlighted box beside Show More, and the word itself not shown). Slack's result shows the part
/// of the message around the match. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPageFoldedMatchTests {
    /// Mistake: a folded card showing its first three lines when its only match lies past them, or marking a match it
    /// folds away, which draws a mark with no word in it.
    @Test func aFoldedCardShowsItsMatchAndNeverAMarkWithoutItsWord() async throws {
        // Arrange
        let filler = Array(repeating: "The quarterly review covers every region, the sales scripts and the support macros.", count: 8)
            .joined(separator: " ")
        let page = try SearchPageRedrawTests.page(texts: [
            "\(filler) The new pricing starts in September.", "The pricing deck is ready. \(filler) Final pricing follows.",
        ])
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }
        let lateEvent = try EventId("$pricing-0")
        let earlyEvent = try EventId("$pricing-1")

        // Act
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == 2 }
        page.refresh()
        let rested = await watch.restOrLoop(page, limit: 20)
        page.view.layoutSubtreeIfNeeded()
        let late = try #require(page.cards.first { $0.result.record.event == lateEvent })
        let early = try #require(page.cards.first { $0.result.record.event == earlyEvent })
        late.layoutSubtreeIfNeeded()
        let excerpt = late.body.shown
        let marked = late.excerpt.map { shown in shown.marked.map { (shown.text.string as NSString).substring(with: $0) } } ?? []

        // Assert
        #expect(rested)
        #expect(!late.drawsRow)
        #expect(marked == ["pricing"])
        #expect(excerpt.string == late.excerpt?.text.string)
        #expect(excerpt.string.contains("Show More"))
        #expect(early.drawsRow)
        #expect(early.row.textView.matchedRanges.count == 1)
    }
}
