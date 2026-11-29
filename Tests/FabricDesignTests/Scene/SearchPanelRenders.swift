import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

extension SearchRenders {
    /// Captures recent and typed suggestions, explicit sender completion and an unsupported modifier notice.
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
            await scene.operate("scene.seedSearchRecents") {
                driver.feeds.abilities = { [.from, .with, .mentions] }
                driver.feeds.recents = InMemoryRecentSearches(["budget review", "glass in:\"Glass Experiments\"", "from:me has:link", "launch plan"])
            }
            var outputs: [RenderOutput] = []
            for size in [DesignSize.standard, Self.narrowest] {
                await scene.operate("scene.focusSearch") {
                    field.escape()
                    window.perform(.search)
                }
                try await scene.settle("recent searches and recent conversations") {
                    driver.panel.headerViews.map(\.header) == [.recentSearches, .recentConversations]
                }
                outputs += try await Self.renderPanel("panel-focused", in: scene, into: folder, size: size)
                await scene.operate("scene.downToRecent") {
                    driver.move(by: 1)
                }
                outputs += try await Self.renderPanel("panel-recent-selected", in: scene, into: folder, size: size)

                try await Self.type("gl", in: window, scene: scene)
                try await scene.settle("two letters: matching conversations and queries") {
                    let headers = driver.panel.headerViews.map(\.header)
                    return headers.contains(.conversations) && headers.contains(.recentSearches)
                }
                outputs += try await Self.renderPanel("panel-typing-short", in: scene, into: folder, size: size)

                try await Self.type("glass", in: window, scene: scene)
                try await scene.settle("the conversation and recent query matching glass") {
                    let headers = driver.panel.headerViews.map(\.header)
                    return headers.contains(.conversations) && headers.contains(.recentSearches)
                }
                outputs += try await Self.renderPanel("panel-typing", in: scene, into: folder, size: size)

                try await Self.type("from:m", in: window, scene: scene)
                try await scene.settle("Me and the people beginning with m") { driver.panel.rowViews.count >= 2 }
                outputs += try await Self.renderPanel("panel-from", in: scene, into: folder, size: size)

                try await Self.type("budget to:", in: window, scene: scene)
                try await scene.settle("the to: notice") { driver.panel.noticeViews.count == 1 }
                outputs += try await Self.renderPanel("panel-missing", in: scene, into: folder, size: size)
            }
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == 48)
        for output in outputs {
            let panels = output.sidecar.views.filter {
                $0.identifier == SearchIdentifier.suggestions.rawValue && $0.visibility == .shown
            }
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(panels.count == 1, "\(output.sidecar.render)")
            #expect(panels.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 })
        }
        // The typed query stays drawn in the toolbar's field above the panel (A47: the critic pass painted the panel over
        // the field and 'from:m' came out as a blank row): its editor's strip holds the query's ink.
        let typed = outputs.filter { ["panel-typing-short", "panel-typing", "panel-from"].contains($0.sidecar.render.state) }
        #expect(typed.count == 24)
        for output in typed {
            let editor = output.sidecar.views.first { $0.className.contains("SearchTokenFieldEditor") && $0.visibility == .shown }
            let spread = editor.map { Self.inkSpread(in: $0.frame, of: output.criticPixels) } ?? 0
            #expect(spread > 0.3, "\(output.sidecar.render): the query's strip spreads \(spread) in luminance")
        }
    }

    /// The spread of luminance across `rect` of `pixels`: about 0 for a blank strip, large where text is drawn.
    static func inkSpread(in rect: DesignRect, of pixels: RenderPixels) -> Double {
        let scale = Double(pixels.scale)
        let luminances = (Int(rect.y * scale)..<Int((rect.y + rect.height) * scale)).flatMap { y in
            (Int(rect.x * scale)..<Int((rect.x + rect.width) * scale)).compactMap { x in pixels.colour(x: x, y: y)?.relativeLuminance }
        }
        guard let low = luminances.min(), let high = luminances.max() else {
            return 0
        }
        return Double(high - low)
    }

    /// Captures a panel state at standard and increased contrast.
    private static func renderPanel(
        _ state: String, in scene: DesignScene, into folder: RenderRunFolder, size: DesignSize
    ) async throws -> [RenderOutput] {
        let standard = try await Self.render(state, in: scene, into: folder, size: size)
        let increased = try await Self.render(state, in: scene, into: folder, size: size, contrast: .high)
        return standard + increased
    }

    /// The narrowest main window: 472 pt wide (`windowMinimum`).
    static let narrowest = DesignSize(width: 472, height: 760)

    /// Scoped search keeps a conversation token in the query field; the unscoped query has no trailing label.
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
            let everywhere = field.field.stringValue
            let labels = field.field.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
            var outputs = try await Self.render("field-query", in: scene, into: folder)
            await scene.operate("scene.findInConversation") {
                field.escape()
                window.findInConversation()
            }
            try await Self.type(field.field.stringValue + "glass", in: window, scene: scene)
            let scoped = field.field.stringValue
            outputs += try await Self.render("field-query-scoped", in: scene, into: folder)
            return (outputs, everywhere, scoped, labels)
        }

        // Assert
        let (outputs, everywhere, scoped, labels) = run.value
        #expect(outputs.count == 4)
        #expect(everywhere == "glass")
        #expect(labels.isEmpty)
        #expect(scoped.hasPrefix("in:") && scoped.contains("Design Review") && scoped.hasSuffix("glass"))
    }
}
