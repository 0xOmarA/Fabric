import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestScratchTesting
import FabricUI
import Testing

/// The results list in the main window as the app composes it (hover batch B17; DESIGN 3.6.3, C64): the list's hover
/// goes through the shared tracker, whose pointer the test sets (`HoverTracker.pointerSource`) where the window's own
/// pointer would be. Only the result under the pointer takes `rowHover`, a scroll under a resting pointer lights the
/// result now under it, nothing stays lit once the pointer leaves, and hovering chooses and opens nothing, so a result
/// only looked at sends nothing; a conversation row chosen from the keyboard shows the chosen tint.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchResultsPointerWindowTests {
    @Test func onlyTheResultUnderThePointerLightsInTheMainWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 4)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 640))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 8 }
        let results = search.results
        let shownBefore = open.session.shownRoom
        var pointer: CGPoint?
        results.hover.pointerSource = { pointer }
        results.pointerCursor.show = { _ in }
        results.view.layoutSubtreeIfNeeded()

        // Act
        var passes: [[String]] = []
        var hands: [PointerShape?] = []
        for index in [1, 2, 0] {
            pointer = try Self.middle(ofCard: index, in: results)
            results.hover.recompute(.move)
            passes.append(Self.tints(of: results))
            hands.append(results.pointerCursor.shown)
        }
        pointer = CGPoint(x: 12, y: 12)
        results.hover.recompute(.move)
        let afterLeaving = (Self.tints(of: results), results.pointerCursor.shown)
        let leftOverResults = results.view.convert(results.view.bounds, to: nil).contains(CGPoint(x: 12, y: 12))
        pointer = try Self.middle(ofCard: 1, in: results)
        results.hover.recompute(.move)
        let resting = try #require(pointer)
        let before = Self.card(under: resting, in: results)
        let pitch = try Self.pitch(in: results)
        results.scrollOffset = CGPoint(x: 0, y: results.scrollOffset.y + pitch)
        results.view.layoutSubtreeIfNeeded()
        let afterScroll = (Self.card(under: resting, in: results), Self.tints(of: results))
        let chosen = results.chosen
        let shownAfter = open.session.shownRoom
        await open.scene.settled { search.search(for: "room") }
        await open.scene.settle { results.items.contains { if case .conversation = $0 { true } else { false } } }
        let conversationRow = try #require(results.items.firstIndex { if case .conversation = $0 { true } else { false } })
        await open.scene.settled { results.table.selectRowIndexes(IndexSet(integer: conversationRow), byExtendingSelection: false) }
        let conversationFills = Self.conversationFills(of: results)
        await open.close()

        // Assert
        #expect(passes == [Self.only(1, of: 8), Self.only(2, of: 8), Self.only(0, of: 8)], "\(passes)")
        #expect(hands == [.pointingHand, .pointingHand, .pointingHand])
        #expect(!leftOverResults, "the point the pointer left for lies over the results")
        #expect(afterLeaving.0 == Array(repeating: "clear", count: 8) && afterLeaving.1 == nil, "kept a look after the pointer left: \(afterLeaving)")
        #expect(before != nil && afterScroll.0 != nil && afterScroll.0 != before, "the scroll moved another card under the pointer: \(String(describing: before)) then \(String(describing: afterScroll.0))")
        if let under = afterScroll.0, let index = results.content?.cards.firstIndex(where: { $0.hit.event == under }) {
            #expect(afterScroll.1 == Self.only(index, of: 8), "after the scroll: \(afterScroll.1)")
        }
        #expect(chosen == nil, "hovering chose a result")
        #expect(shownAfter == shownBefore, "hovering opened a result")
        #expect(conversationFills.filter { $0 == "chosen" }.count == 1 && !conversationFills.isEmpty, "\(conversationFills)")
    }

    /// The tints drawn over the loaded cards, in the cards' order: `rowHover`, `chosen` or `clear`.
    static func tints(of results: SearchResultsViewController) -> [String] {
        let cards = (results.content?.cards ?? []).map(\.hit.event)
        var drawn: [EventId: String] = [:]
        results.table.enumerateAvailableRowViews { view, _ in
            guard let card = view as? SearchMessageCardView else {
                return
            }
            drawn[card.card.hit.event] = name(of: card.drawnTint, in: card)
        }
        return cards.map { drawn[$0] ?? "clear" }
    }

    /// The fills of the loaded conversation rows, top to bottom.
    static func conversationFills(of results: SearchResultsViewController) -> [String] {
        var fills: [(Int, String)] = []
        results.table.enumerateAvailableRowViews { view, row in
            if case .conversation = results.items[row] {
                fills.append((row, name(of: view.layer?.backgroundColor, in: view)))
            }
        }
        return fills.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// `colour` named as a result's look in `view`'s appearance.
    static func name(of colour: CGColor?, in view: NSView) -> String {
        guard let colour, (NSColor(cgColor: colour)?.alphaComponent ?? 0) > 0 else {
            return "clear"
        }
        var named = "other"
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if colour == FabricColor.color(.rowHover).cgColor {
                named = "rowHover"
            } else if colour == FabricColor.color(.selectedCardTint).cgColor {
                named = "chosen"
            }
        }
        return named
    }

    /// The looks of `count` cards with only `index` under the pointer.
    static func only(_ index: Int, of count: Int) -> [String] {
        (0..<count).map { $0 == index ? "rowHover" : "clear" }
    }

    /// The middle of the card at `index` among the results' cards, in window coordinates.
    static func middle(ofCard index: Int, in results: SearchResultsViewController) throws -> CGPoint {
        let event = try #require(results.content?.cards[index].hit.event)
        let row = try #require(results.items.firstIndex { if case .message(let card) = $0 { card.hit.event == event } else { false } })
        let view = try #require(results.table.rowView(atRow: row, makeIfNecessary: true))
        return view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// The card under `point` (window coordinates), by the list's own layout.
    static func card(under point: CGPoint, in results: SearchResultsViewController) -> EventId? {
        let row = results.table.row(at: results.table.convert(point, from: nil))
        guard results.items.indices.contains(row), case .message(let card) = results.items[row] else {
            return nil
        }
        return card.hit.event
    }

    /// From one card's row to the next one's.
    static func pitch(in results: SearchResultsViewController) throws -> CGFloat {
        let rows = results.items.indices.filter { if case .message = results.items[$0] { true } else { false } }
        let first = try #require(rows.first)
        let second = try #require(rows.dropFirst().first)
        return results.table.rect(ofRow: second).minY - results.table.rect(ofRow: first).minY
    }

    /// The middle of `view`, moved by `offset`, in window coordinates.
    static func middle(of view: NSView, offset: CGPoint = .zero) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.midX + offset.x, y: frame.midY + offset.y)
    }
}
