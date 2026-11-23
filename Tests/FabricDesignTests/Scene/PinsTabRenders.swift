import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The conversation header's Pins tab in the production main window over the design corpus (DESIGN.md 3.13.7, 3.7.3):
/// the Design Review room pins Ben's toolbar message and Priya's code block. With the Pins tab chosen, the window renders
/// in light and dark with the two pinned messages as cards in the list's order, each holding its message drawn by the
/// transcript's row, and the header's Pins tab drawing its count. While a pin is still being fetched, its card is a
/// skeleton between the others. Each case clones the template of Design Review's relations, built before the suite's
/// tests (`.designTemplates`), so a case's time is its clone's and its renders'.
@MainActor
@Suite(.serialized, .scratchDirectory, .designTemplates([.seeded(PinsTabTemplate.recipe)]))
struct PinsTabRenders {
    /// What the cases seed.
    nonisolated static let recipe = PinsTabTemplate.recipe
    /// The words of the two pinned messages, in the pinned list's order.
    static let pinnedWords = ["The toolbar items line up with the cards now.", "Here is the inset I used:"]
    /// A pin between the two whose event the store lacks, so the tab fetches it by ID.
    static let pendingPin = "$pending-pin:example.org"
    /// The fetch of one event by ID (`GET /rooms/{roomId}/event/{eventId}`), which the case holds on the world.
    static let eventFetch = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/")

    /// Each appearance of set A renders the window with the Pins tab chosen, each PNG beside its sidecar; the sidecar
    /// draws the two pinned messages' words, Ben's above Priya's, inside the cards, and the Pins tab's label with its count.
    @Test func pinsTabRendersInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "pins-tab")

        // Act
        let run = try await DesignScene.run(seeding: Self.recipe) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the Design Review header") { window.shownFacts?.room == room }
            window.header.select(.pins)
            try await scene.settle("the two pinned messages drawn") {
                window.pinsTab?.shownCards.count == 2 && window.pinsTab?.shownCards.allSatisfy { !$0.row.drawnLines.isEmpty } == true
                    && window.header.pinCount == 2
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "design-review-pins", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path) && FileManager.default.fileExists(atPath: output.sidecarURL.path))
            let views = output.sidecar.views
            let cards = views.filter { $0.className.hasSuffix(".PinCardView") }.sorted { $0.frame.y < $1.frame.y }
            #expect(cards.count == 2, "\(output.sidecar.render)")
            let tops = Self.pinnedWords.map { words in
                views.first { view in view.textRuns.contains { $0.text.contains(words) } }?.frame.y
            }
            #expect(tops.allSatisfy { $0 != nil }, "\(output.sidecar.render): \(tops)")
            if let first = tops[0], let second = tops[1] {
                #expect(first < second, "\(output.sidecar.render)")
            }
            let pinsLabel = views.first { $0.className.hasSuffix(".HeaderTabButton") && $0.textRuns.map(\.text).joined().hasPrefix("Pins") }
            #expect(pinsLabel?.textRuns.map(\.text).joined() == "Pins\u{2009}2", "\(output.sidecar.render)")
        }
    }

    /// Ava pins a third message between the two whose event Noor's store lacks, and the world holds its fetch by ID:
    /// once the loading wait (150 ms) has passed, each appearance of set A renders the tab with Ben's card, a skeleton
    /// card for the pin being fetched, then Priya's card; the skeleton is part of the second card and reads nothing to
    /// VoiceOver. Answered 404 afterwards, the pin leaves the list.
    @Test func pinsTabRendersWhileAPinLoads() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "pins-tab")
        let pending = try EventId(Self.pendingPin)

        // Act
        let run = try await DesignScene.run(seeding: Self.recipe) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            let world = scene.worlds.org
            world.server.hold(Self.eventFetch) { $0.path.contains("/event/") }
            await scene.show(room, in: session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the Design Review header") { window.shownFacts?.room == room }
            window.header.select(.pins)
            try await scene.settle("the two pinned messages drawn") { window.pinsTab?.shownCards.count == 2 }
            let pinned = [try corpus.event("ben-toolbar"), pending, try corpus.event("priya-code")]
            try await corpus.putState(as: .ava, in: room, type: "m.room.pinned_events", content: ["pinned": .array(pinned.map { .string($0.rawValue) })])
            try await scene.settle("the pending pin's fetch held") {
                window.pinsTab?.shownPins.count == 3 && world.server.parked.contains { $0.request.path.contains("/event/") }
            }
            await scene.advance(by: .milliseconds(150))
            try await scene.settle("the pending pin's skeleton card shown") { window.pinsTab?.shownCards.count == 3 }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "design-review-pins-loading", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            world.server.answerAlways(Self.eventFetch, with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Event not found.")))
            world.server.release(Self.eventFetch)
            try await scene.settle("the pin that cannot be fetched left out") { window.pinsTab?.shownCards.count == 2 }
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        for output in outputs {
            let views = output.sidecar.views
            let cards = views.filter { $0.className.hasSuffix(".PinCardView") }.sorted { $0.frame.y < $1.frame.y }
            #expect(cards.count == 3, "\(output.sidecar.render)")
            let tree = SidecarTree(output.sidecar)
            let skeletonCards = cards.filter { card in
                tree.descendants(of: card).contains { $0.className.hasSuffix(".SkeletonView") && $0.visibility == .shown }
            }.map(\.id)
            #expect(skeletonCards == cards.dropFirst().prefix(1).map(\.id), "\(output.sidecar.render): \(skeletonCards)")
            let tops = Self.pinnedWords.map { words in
                views.first { view in view.textRuns.contains { $0.text.contains(words) } }?.frame.y
            }
            if let first = tops[0], let second = tops[1], cards.count == 3 {
                #expect(first < cards[1].frame.y && cards[1].frame.y < second, "\(output.sidecar.render): \(tops)")
            } else {
                Issue.record("\(output.sidecar.render): the pinned words are not drawn: \(tops)")
            }
        }
    }
}

/// The template `PinsTabRenders`' cases clone (named apart from the suite, whose `@Suite` traits cannot read the
/// suite's own members).
enum PinsTabTemplate {
    /// Design Review with its relations, whose last step pins two messages.
    nonisolated static let recipe = CorpusRecipe(parts: [.designReview(.relations)])
}
