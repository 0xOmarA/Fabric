import AppKit
import FabricCore
import FabricPresentation
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// A result whose matched word lies in the part of its message folded behind Show More (the owner's report 10 of
/// 2026-11-22: an empty highlighted box beside Show More, and the word itself not shown). Slack's result shows the part
/// of the message around the match. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPageFoldedMatchTests {
    /// A short multi-line message must not omit steps between its opening
    /// and closing sentences or offer to expand an already complete result.
    @Test func aShortChecklistKeepsEveryLine() async throws {
        let body = "Pricing checklist\nPaper\nSpine width\nEndpaper\nCover\nConfirm stock."
        let page = try SearchPageRedrawTests.page(texts: [body])
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == 1 }
        page.refresh()
        let rested = await watch.restOrLoop(page, limit: 20)
        let card = try #require(page.cards.first)
        let shown = try #require(card.row.textView.text)
        #expect(rested && !card.folded)
        #expect(shown.lines.count == 6)
        #expect(shown.attributedString.string.contains("Spine width"))
    }

    @Test func expandingALateHitKeepsTheMatchingLineInView() async throws {
        let body = (0..<130).map { $0 == 119 ? "York pricing samples" : "Dispatch \($0)" }.joined(separator: "\n")
        let page = try SearchPageRedrawTests.page(texts: [body])
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == 1 }
        page.refresh()
        await page.settled()
        let card = try #require(page.cards.first)
        let text = card.row.textView
        #expect(card.folded && text.matchedRanges.count == 1)
        card.showWhole()
        await page.settled()
        let hit = try #require(text.matchedRanges.first)
        let box = try #require(text.text?.selectionRects(for: hit).first?.cgRect)
        let mark = text.convert(box, to: page.document)
        #expect(card.whole && page.document.visibleRect.contains(mark))
    }

    /// Mistake: a folded card showing its first three lines when its only match lies past them, marking a match it
    /// folds away (a mark with no word in it), or drawn by another design than the card whose match is in its opening;
    /// or the lines around the match starting mid-message with nothing saying text above was left out (LEAD-1: Slack
    /// starts such an excerpt with "…"), or a card that starts at its message's start saying so.
    @Test func aFoldedCardShowsItsMatchAndNeverAMarkWithoutItsWord() async throws {
        let filler = Array(repeating: "The quarterly review covers every region, the sales scripts and the support macros.", count: 8)
            .joined(separator: " ")
        let page = try SearchPageRedrawTests.page(texts: [
            "\(filler) The new pricing starts in September.", "The pricing deck is ready. \(filler) Final pricing follows.",
        ])
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }
        let lateEvent = try EventId("$pricing-0")
        let earlyEvent = try EventId("$pricing-1")

        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == 2 }
        page.refresh()
        let rested = await watch.restOrLoop(page, limit: 20)
        page.view.layoutSubtreeIfNeeded()
        let late = try #require(page.cards.first { $0.result.record.event == lateEvent })
        let early = try #require(page.cards.first { $0.result.record.event == earlyEvent })
        late.layoutSubtreeIfNeeded()
        let shown = late.row.textView.text
        let marked = late.row.textView.matchedRanges
        let string = (shown?.attributedString.string ?? "") as NSString
        let shownLines = shown?.lines ?? []
        let markShown = marked.allSatisfy { range in shownLines.contains { $0.range.utf16Range.contains(range.lowerBound.utf16Offset) } }
        let earlyString = early.row.textView.text?.attributedString.string ?? ""

        #expect(rested)
        #expect(late.drawsRow && early.drawsRow, "both are drawn by the one row")
        #expect(late.folded && early.folded)
        #expect(marked.map { string.substring(with: NSRange($0.utf16Range)) } == ["pricing"])
        #expect(markShown, "the mark is on a line the folded card shows")
        #expect(shownLines.count == SearchPageMetrics.bodyLines)
        #expect(early.row.textView.matchedRanges.count == 1)
        #expect(string.hasPrefix("\u{2026}"), "the excerpt says text above it was left out: \(string.substring(to: min(40, string.length)))")
        #expect(earlyString.hasPrefix("The pricing deck"), "\(earlyString.prefix(40))")
    }
}
