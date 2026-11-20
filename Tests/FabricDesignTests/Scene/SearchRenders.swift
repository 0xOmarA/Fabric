import AppKit
import FabricAppRole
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
/// Conversation; the results card beside its conversation per tab, with no results, and the stack at 960 pt.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchRenders {
    /// The corpus parts search renders seed: design-review with its files, glass-experiments (unencrypted, messages that
    /// match "glass"), a direct conversation and the spaces of row 8.
    nonisolated static let parts: [CorpusPart] = [.designReview(.files), .row(.glassExperiments), .row(.aliceDirect), .row(.spaces)]

    /// Every search state renders light and dark, each drawing the field and the card; the results renders draw the
    /// results card's header with its title and its four tabs, and the typing renders the suggestions panel.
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
            let results = try #require(window.search?.results)
            try await scene.settle("the glass results") { results.items.contains { if case .message = $0 { true } else { false } } }
            outputs += try await Self.render("results-all", in: scene, into: folder)
            let first = try #require(results.content?.cards.first?.hit.event)
            await scene.operate("scene.chooseResult") {
                results.choose(first)
            }
            try await scene.settle("the chosen result's conversation") { session.shownRoom == results.content?.cards.first?.hit.room }
            try await scene.settle("the chosen result's flash on its row") { Self.flashes(first, in: window.timeline) }
            outputs += try await Self.render("results-chosen", in: scene, into: folder)
            for tab in [SearchTab.messages, .conversations] {
                await scene.operate("scene.chooseTab") {
                    results.choose(tab: tab)
                }
                outputs += try await Self.render("results-\(SearchWords.tab(tab).lowercased())", in: scene, into: folder)
            }
            await scene.operate("scene.searchHeader") {
                results.choose(tab: .all)
                window.search?.search(for: "header")
            }
            try await scene.settle("the header files") { results.content?.input.files.count == 2 }
            outputs += try await Self.render("results-files-group", in: scene, into: folder)
            await scene.operate("scene.chooseFiles") {
                results.choose(tab: .files)
            }
            outputs += try await Self.render("results-files", in: scene, into: folder)
            await scene.operate("scene.searchNothing") {
                results.choose(tab: .all)
                window.search?.search(for: "zzqqxx")
            }
            try await scene.settle("no results") { results.items.contains { if case .empty = $0 { true } else { false } } }
            outputs += try await Self.render("results-none", in: scene, into: folder)
            await scene.operate("scene.searchGlassAgain") {
                window.search?.search(for: "glass")
            }
            try await scene.settle("the glass results again") { results.items.contains { if case .message = $0 { true } else { false } } }
            outputs += try await Self.render("results-stack", in: scene, into: folder, size: Self.narrow)
            await scene.operate("scene.chooseNarrow") {
                results.choose(first)
            }
            outputs += try await Self.render("results-stack-chosen", in: scene, into: folder, size: Self.narrow)
            return outputs
        }

        // Assert
        let outputs = run.value
        #expect(outputs.count == 28)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(ShellRenders.regions(of: output.sidecar).isSuperset(of: [.field, .card]), "\(output.sidecar.render)")
        }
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
