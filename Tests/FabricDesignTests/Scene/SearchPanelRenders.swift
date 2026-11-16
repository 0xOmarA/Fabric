import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

extension SearchRenders {
    /// The owner's order's suggestions panel (DESIGN.md 3.6.8.2) in the assembled window over the
    /// design corpus, light and dark, beside today's panel until the lead's switch: focused and empty (the quick filters
    /// with In This Conversation, four recent searches, the recent conversations, the footer), typing "glass" (the query
    /// rows, the conversation, the messages), at `from:m` (Me and Maya), More's list of filters and the one-line notice of
    /// `to:`. Each state is settled on the panel's own content before it is drawn.
    @Test func searchPanelRendersEveryState() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-panel")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let glass = try #require(corpus.manifest.rooms[.glassExperiments])
            let review = try #require(corpus.manifest.rooms[.designReview])
            let window = try #require(scene.composition.window)
            await scene.show(glass, in: session)
            await scene.show(review, in: session)
            let field = window.searchField
            let driver = field.driver
            await scene.operate("scene.orderedPanel") {
                field.panelGeneration = .ordered
                driver.feeds.recents = InMemoryRecentSearches(["budget review", "glass in:\"Glass Experiments\"", "from:me has:link", "launch plan"])
            }
            var outputs: [RenderOutput] = []

            await scene.operate("scene.focusSearch") {
                window.perform(.search)
            }
            try await scene.settle("the quick filters, recent searches and recent conversations") {
                driver.panel.chipRow?.chipViews.count == 6 && driver.panel.headerViews.map(\.header) == [.recentSearches, .recentConversations]
            }
            outputs += try await Self.render("panel-focused", in: scene, into: folder)

            try await Self.type("glass", in: window, scene: scene)
            try await scene.settle("the conversation and messages matching glass") {
                let headers = driver.panel.headerViews.map(\.header)
                return headers.contains(.conversations) && headers.contains(.messages)
            }
            outputs += try await Self.render("panel-typing", in: scene, into: folder)

            try await Self.type("from:m", in: window, scene: scene)
            try await scene.settle("Me and the people beginning with m") { driver.panel.rowViews.count >= 2 }
            outputs += try await Self.render("panel-from", in: scene, into: folder)

            try await Self.type("", in: window, scene: scene)
            await scene.operate("scene.more") {
                driver.act(onChip: .more)
            }
            try await scene.settle("the filter list") { driver.panel.rowViews.count == SearchPanelModifier.allCases.count }
            outputs += try await Self.render("panel-filters", in: scene, into: folder)

            try await Self.type("budget to:", in: window, scene: scene)
            try await scene.settle("the to: notice") { driver.panel.noticeViews.count == 1 }
            outputs += try await Self.render("panel-missing", in: scene, into: folder)
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == 10)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
    }

    /// Today's field holding a query of the whole account, rendered light and dark: it draws the query and the clear
    /// button and nothing else, as Slack's does; the server's name is never painted beside the query (the lead saw
    /// "example.org" at the field's right end in the results page's renders). Find in Conversation still names the
    /// conversation. Fails if the field's trailing label shows while the field is not scoped.
    @Test func searchFieldWithAQueryDrawsNoServerName() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-field-query")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let review = try #require(corpus.manifest.rooms[.designReview])
            let window = try #require(scene.composition.window)
            await scene.show(review, in: corpus.session)
            let field = window.searchField
            try await Self.type("glass", in: window, scene: scene)
            let everywhere = (field.scopeLabel.isHidden, field.scopeLabel.stringValue)
            var outputs = try await Self.render("field-query", in: scene, into: folder)
            await scene.operate("scene.findInConversation") {
                field.escape()
                window.findInConversation()
            }
            try await Self.type("glass", in: window, scene: scene)
            let scoped = (field.scopeLabel.isHidden, field.scopeLabel.attributedStringValue.string)
            outputs += try await Self.render("field-query-scoped", in: scene, into: folder)
            return (outputs, everywhere, scoped)
        }

        // Assert
        let (outputs, everywhere, scoped) = run.value
        #expect(outputs.count == 4)
        #expect(everywhere.0, "the field drew \"\(everywhere.1)\" beside the query")
        #expect(!scoped.0 && scoped.1.contains("Design Review"), "\(scoped)")
    }
}
