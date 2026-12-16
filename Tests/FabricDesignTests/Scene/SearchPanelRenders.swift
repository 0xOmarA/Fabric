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
    /// The narrowest main window: 470 pt wide (`windowMinimum`).
    static let narrowest = DesignSize(width: 470, height: 760)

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
