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

/// Search (DESIGN.md 3.6, C63, C64) rendered over the design corpus through `DesignScene`, light and dark: the field
/// idle, focused with recents, typing with conversations and an address row, scoped by Find in
/// Conversation; the results page by kind, with no results, and beside or stacked with its conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchRenders {
    /// The corpus parts search renders seed: design-review with its files, glass-experiments (unencrypted, messages that
    /// match "glass"), a direct conversation and the spaces of row 8.
    nonisolated static let parts: [CorpusPart] = [.designReview(.files), .row(.glassExperiments), .row(.aliceDirect), .row(.spaces)]

    /// Every search state renders light and dark, each drawing the field and the card; the results renders draw the
    /// page's header and the kind chooser, and the typing renders the suggestions panel.
    @Test func searchRendersEveryState() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let glass = try #require(manifest.rooms[.glassExperiments])
            let review = try #require(manifest.rooms[.designReview])
            let window = try #require(scene.composition.window)
            await scene.show(glass, in: session)
            await scene.show(review, in: session)
            var outputs: [RenderOutput] = []
            outputs += try await Self.render("field-idle", in: scene, into: folder)

            await scene.operate("scene.focusSearch") {
                window.perform(.search)
            }
            try await scene.settle("the recent conversations") {
                window.searchField.driver.panel.headerViews.contains { $0.header == .recentConversations }
            }
            outputs += try await Self.render("field-focused", in: scene, into: folder)

            try await Self.type("glass", in: window, scene: scene)
            try await scene.settle("the conversations matching glass") {
                window.searchField.driver.panel.headerViews.contains { $0.header == .conversations }
            }
            outputs += try await Self.render("field-typing", in: scene, into: folder)

            try await Self.type("#glass-experiments:example.org", in: window, scene: scene)
            outputs += try await Self.render("field-address", in: scene, into: folder)

            await scene.operate("scene.clearSearch") {
                window.searchField.escape()
                window.findInConversation()
            }
            try await Self.type(window.searchField.field.stringValue + "glass", in: window, scene: scene)
            outputs += try await Self.render("field-scoped", in: scene, into: folder)

            await scene.operate("scene.searchGlass") {
                window.searchField.escape()
                window.search?.search(for: "glass")
            }
            let page = try #require(window.search?.page)
            try await scene.settle("the glass results") { !page.cards.isEmpty }
            outputs += try await Self.render("results-messages", in: scene, into: folder)
            let card = try #require(page.cards.first)
            let first = card.result.record.event
            await scene.operate("scene.chooseResult") {
                page.choose(first)
            }
            try await scene.settle("the chosen result's conversation") { session.shownRoom == card.result.record.room }
            try await scene.settle("the chosen result's flash on its row") { Self.flashes(first, in: window.timeline) }
            outputs += try await Self.render("results-chosen", in: scene, into: folder)
            await scene.operate("scene.chooseConversations") {
                page.model.choose(SearchResultKind.conversations)
            }
            try await scene.settle("the conversations") { Self.shows(.conversations, in: page) }
            outputs += try await Self.render("results-conversations", in: scene, into: folder)
            await scene.operate("scene.searchHeaderFiles") {
                page.model.choose(SearchResultKind.files)
                window.search?.search(for: "header")
            }
            try await scene.settle("the header files") { Self.shows(.files, in: page) }
            outputs += try await Self.render("results-files", in: scene, into: folder)
            await scene.operate("scene.searchNothing") {
                page.model.choose(SearchResultKind.messages)
                window.search?.search(for: "zzqqxx")
            }
            try await scene.settle("no results") { !page.emptyTitle.isHidden && page.cards.isEmpty && Self.shows(.messages, in: page) }
            outputs += try await Self.render("results-none", in: scene, into: folder)
            await scene.operate("scene.searchGlassAgain") {
                window.search?.search(for: "glass")
            }
            try await scene.settle("the glass results again") { !page.cards.isEmpty }
            outputs += try await Self.render("results-stack", in: scene, into: folder, size: Self.narrow)
            await scene.operate("scene.chooseNarrow") {
                page.choose(first)
            }
            outputs += try await Self.render("results-stack-chosen", in: scene, into: folder, size: Self.narrow)
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == 24)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(ShellRenders.regions(of: output.sidecar).isSuperset(of: [.field, .card]), "\(output.sidecar.render)")
        }
    }

    /// Whether the page has received a result of the requested kind.
    static func shows(_ kind: SearchResultKind, in page: SearchResultsPageController) -> Bool {
        if case .shown(let shown) = page.model.state {
            return shown.request.kind == kind
        }
        return false
    }

    /// Whether the row of `event` the table shows draws the jump flash and marks the matched words: the corpus's
    /// chosen result is the account's own message, whose row keeps its echo's identity.
    static func flashes(_ event: EventId, in timeline: TimelineViewController) -> Bool {
        timeline.displayed.indices.contains { index in
            guard TimelineViewController.shows(event, timeline.displayed[index]),
                let view = timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
            else {
                return false
            }
            return view.jumpFlash != nil && !view.textView.matchedRanges.isEmpty
        }
    }

    /// The narrow window of the stack (3.6.3: below 980 pt the results card replaces the conversation card).
    static let narrow = DesignSize(width: 960, height: 760)

    /// Renders the window in light and dark at the supplied size and contrast.
    static func render(
        _ state: String, in scene: DesignScene, into folder: RenderRunFolder, size: DesignSize = .standard, contrast: DesignContrast = .standard
    ) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, contrast: contrast, in: scene)
            let key = try RenderKey(surface: "s4-search", state: state, appearance: appearance, contrast: contrast, size: size)
            outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
        }
        return outputs
    }

    /// Types `text` into the focused field as one change, as the field editor reports it.
    static func type(_ text: String, in window: MainWindowController, scene: DesignScene) async throws {
        await scene.operate("scene.type") {
            window.window?.makeFirstResponder(window.searchField.field)
            window.searchField.field.stringValue = text
            (window.window?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            window.searchField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: window.searchField.field))
        }
        await scene.rest()
    }
}
