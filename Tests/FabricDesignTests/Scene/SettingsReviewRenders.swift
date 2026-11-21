import AppKit
import FabricTestHarness
import FabricTestScratchTesting
import SwiftUI
import Testing

@testable import FabricUI

/// Settings' review forms retain their footer after a long body reaches the shared viewport.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsReviewRenders {
    /// Thirty diagnostics remain in an internal scroll view, below the title and above Done.
    @Test func longThemeDiagnosticsKeepTheDoneActionOutsideTheViewport() throws {
        // Arrange
        DrawnTextReader.enable()
        let addedKeys = (1...30).map { number in "\"misspelled-role-\(number)\": \"#585858\"" }.joined(separator: ",\n")
        let source = """
            {"$schema":"fabric-theme-1", "version":1, "name":"Example Theme", "light":{}, \(addedKeys)}
            """
        let model = ThemeSettingsModel(actions: .inert)
        model.review(Array(source.utf8), file: "example.json")
        let view = ThemeReviewSheet(model: model)
        let folder = try DesignRenders.folder(named: "settings-review")
        let host = NSHostingView(rootView: view)
        let window = Self.window(host)

        // Act
        let size = host.fittingSize
        let scroll = try #require(Self.descendants(of: host).compactMap { $0 as? NSScrollView }.first)
        let outputs = try Self.render(view, state: "theme-diagnostics", in: folder)
        let allDiagnostics = if case .refused(_, let problems) = model.review { problems.count } else { 0 }
        let labels = SwiftUIElements.labels(in: host)
        let documentHeight = scroll.documentView?.bounds.height ?? 0
        let visibleHeight = scroll.contentView.bounds.height
        window.close()

        // Assert
        #expect(allDiagnostics >= 30)
        #expect(size.width == 520 && size.height < 640 && documentHeight > visibleHeight)
        #expect(labels.contains(ThemePaneCopy.done))
        #expect(outputs.allSatisfy { $0.sidecar.render.size.height < 640 })
    }

    /// Refusal leaves the adjusted theme and distinct retry action in the real review across all appearances.
    @Test func reviewedThemeKeepsItsAdjustedDraftUntilTheWriteSucceeds() throws {
        // Arrange
        DrawnTextReader.enable()
        let source = ##"{"$schema":"fabric-theme-1","version":1,"name":"Low Tide","light":{"listPane":"#8A8A8A"}}"##
        var completions: [@MainActor (Bool) -> Void] = []
        var changes: [ThemeChange] = []
        let model = ThemeSettingsModel(actions: ThemeSettingsActions(
            chooseFile: { _ in }, chooseDestination: { _, _ in },
            write: { change, done in
                changes.append(change)
                completions.append(done)
            }))
        model.review(Array(source.utf8), file: "low-tide.json")
        let view = ThemeReviewSheet(model: model)
        let folder = try DesignRenders.folder(named: "settings-review")

        // Act
        let unresolved = try Self.render(view, state: "theme-review-unresolved", in: folder)
        for _ in 0..<50 {
            guard case .contrast(let review) = model.review, let failure = review.remaining.first(where: { $0.nearest != nil }) else { break }
            model.takeNearest(failure)
        }
        guard case .contrast(let draft) = model.review else {
            Issue.record("The contrast review disappeared before it passed.")
            return
        }
        let ready = try Self.render(view, state: "theme-review-ready", in: folder)
        model.addReviewed()
        model.closeReview()
        model.addReviewed()
        let pending = try Self.render(view, state: "theme-review-saving", in: folder)
        let firstWrite = try #require(completions.first)
        firstWrite(false)
        let currentDraft = model.review
        let failed = try Self.render(view, state: "theme-review-refused", in: folder)
        model.retryWrite()
        firstWrite(true)
        let whileRetrying = model.review
        let lastWrite = try #require(completions.last)
        lastWrite(true)

        // Assert
        #expect(!draft.taken.isEmpty && draft.remaining.isEmpty)
        #expect(unresolved.allSatisfy { !RenderedText.contains(ThemePaneCopy.allPass, in: RenderedText.texts(in: $0.sidecar)) })
        #expect(ready.allSatisfy { RenderedText.contains(ThemePaneCopy.allPass, in: RenderedText.texts(in: $0.sidecar)) })
        #expect(pending.allSatisfy { RenderedText.contains("Saving the theme…", in: RenderedText.texts(in: $0.sidecar)) })
        #expect(failed.allSatisfy { output in
            let drawn = RenderedText.texts(in: output.sidecar)
            return RenderedText.contains("Fabric couldn’t save the theme.", in: drawn) && RenderedText.contains(AccountFormCopy.tryAgain, in: drawn)
        })
        #expect(changes == Array(repeating: .keep(draft.adjusted, reviewed: true), count: 2))
        #expect(currentDraft == .contrast(draft) && whileRetrying == .contrast(draft))
        #expect(model.review == nil && model.write == .idle)
    }

    /// A first failed read and a failed refresh show one recovery action without replacing the selected theme.
    @Test func unreadCatalogueKeepsTheSameThemePicksAndOffersOneRetry() throws {
        // Arrange
        DrawnTextReader.enable()
        let source = ##"{"$schema":"fabric-theme-1","version":1,"name":"Harbour","light":{"listSelected":"#E5F3FF"}}"##
        let theme = try #require(ThemeFile.read(Array(source.utf8)).theme)
        let fresh = ThemeSettingsModel(actions: .inert)
        let listing = ThemeListing(id: 7, theme: theme)
        var readRequests = 0
        let model = ThemeSettingsModel(actions: ThemeSettingsActions(
            chooseFile: { _ in }, chooseDestination: { _, _ in }, write: { _, done in done(false) }, readCatalogue: { readRequests += 1 }))
        model.show([listing], chosen: listing.id)
        let view = ThemeRows(model: model)
        let folder = try DesignRenders.folder(named: "settings-review")

        // Act
        let selected = try Self.render(view, state: "theme-selected", in: folder)
        fresh.catalogueUnavailable()
        let initial = try Self.render(ThemeRows(model: fresh), state: "theme-first-read-refused", in: folder)
        model.catalogueUnavailable()
        let failed = try Self.render(view, state: "theme-refresh-refused", in: folder)
        let current = (model.chosen, model.listings)
        model.retryCatalogue()
        model.retryCatalogue()
        let reading = try Self.render(view, state: "theme-catalogue-retry", in: folder)

        // Assert
        #expect(selected.allSatisfy { output in
            let drawn = RenderedText.texts(in: output.sidecar)
            let showsOverride = RenderedText.contains(ThemePaneCopy.increasedContrast, in: drawn)
            return RenderedText.contains(ThemePaneCopy.onePalette(theme) ?? "", in: drawn) && showsOverride == (output.sidecar.render.contrast == .high)
        })
        #expect((initial + failed).allSatisfy { output in
            let drawn = RenderedText.texts(in: output.sidecar)
            return RenderedText.contains(ThemePaneCopy.unreadableCatalogue, in: drawn) && RenderedText.contains(AccountFormCopy.tryAgain, in: drawn)
        })
        #expect(failed.allSatisfy { RenderedText.contains(ThemePaneCopy.export, in: RenderedText.texts(in: $0.sidecar)) })
        #expect(initial.allSatisfy { !RenderedText.contains(ThemePaneCopy.export, in: RenderedText.texts(in: $0.sidecar)) })
        #expect(reading.allSatisfy { RenderedText.contains(ThemePaneCopy.readingCatalogue, in: RenderedText.texts(in: $0.sidecar)) })
        #expect(readRequests == 1 && current.0 == listing.id && current.1 == [listing] && model.catalogue == .reading)
    }

    /// Pending and refused choices stay under the menu, and Remove's outcomes stay with the theme actions.
    @Test func themeChoiceAndRemovalEachShowTheirOwnOutcome() throws {
        // Arrange
        DrawnTextReader.enable()
        let source = ##"{"$schema":"fabric-theme-1","version":1,"name":"Harbour","light":{"listSelected":"#E5F3FF"}}"##
        let theme = try #require(ThemeFile.read(Array(source.utf8)).theme)
        let listing = ThemeListing(id: 7, theme: theme)
        var completions: [@MainActor (Bool) -> Void] = []
        var changes: [ThemeChange] = []
        let model = ThemeSettingsModel(actions: ThemeSettingsActions(
            chooseFile: { _ in }, chooseDestination: { _, _ in },
            write: { change, done in
                changes.append(change)
                completions.append(done)
            }))
        model.show([listing], chosen: listing.id)
        let view = ThemeRows(model: model)
        let folder = try DesignRenders.folder(named: "settings-review")

        // Act
        model.choose(index: 0)
        model.removeChosen()
        let choosing = try Self.render(view, state: "theme-choice-saving", in: folder)
        completions.last?(false)
        let choiceRefused = try Self.render(view, state: "theme-choice-refused", in: folder)
        model.removeChosen()
        let removing = try Self.render(view, state: "theme-removal-saving", in: folder)
        completions.last?(false)
        let removeRefused = try Self.render(view, state: "theme-removal-refused", in: folder)
        model.retryWrite()

        // Assert
        #expect(changes == [.choose(nil), .remove(listing.id), .remove(listing.id)])
        #expect(model.chosen == listing.id && model.listings == [listing])
        #expect(choosing.allSatisfy { RenderedText.contains("Changing the appearance…", in: RenderedText.texts(in: $0.sidecar)) })
        #expect(choiceRefused.allSatisfy { RenderedText.contains("Fabric couldn’t change the selected theme.", in: RenderedText.texts(in: $0.sidecar)) })
        #expect(removing.allSatisfy { RenderedText.contains("Removing the theme…", in: RenderedText.texts(in: $0.sidecar)) })
        #expect(removeRefused.allSatisfy { RenderedText.contains("Fabric couldn’t remove the theme.", in: RenderedText.texts(in: $0.sidecar)) })
    }

    /// The twelve-account sheet pins its decisions and shows the submitted scope while its controls are disabled.
    @Test func longApprovalRetainsItsSubmittedChoiceAndPinnedActions() async throws {
        // Arrange
        DrawnTextReader.enable()
        let accounts = (1...12).map { AgentApprovalAccount(id: "account-\($0)", name: "@member\($0):example.org") }
        let approval = AgentApproval(
            code: "E7Q-12Z", title: AgentsCopy.approvalTitle("Example Helper"), lines: ["Example executable"],
            warning: "This also permits other programs that can run this helper.", needsAcknowledgement: true,
            accounts: accounts, readOnlySentence: "The helper may read conversations.",
            readAndSendSentence: "The helper may read conversations and send messages for these selected accounts.",
            readAndSendTakesFiles: true)
        var choice = approval.initialChoice
        choice.understood = true
        choice.readAndSend = true
        choice.accounts = Set(accounts.suffix(2).map(\.id))
        var actions: [AgentsAction] = []
        let sending = AgentApprovalSheet(approval: approval, failed: false, saving: true, submitted: choice) { actions.append($0) }
        let failed = AgentApprovalSheet(approval: approval, failed: true, submitted: choice) { actions.append($0) }
        let folder = try DesignRenders.folder(named: "settings-review")
        let host = NSHostingView(rootView: sending)
        let window = Self.window(host)

        // Act
        let scroll = try #require(Self.descendants(of: host).compactMap { $0 as? NSScrollView }.first)
        let size = host.fittingSize
        let outputs = try Self.render(sending, state: "approval-writing", in: folder)
        _ = SwiftUIElements.press("Close", in: host)
        _ = SwiftUIElements.press(AgentsCopy.dontAllow, in: host)
        _ = SwiftUIElements.press(AgentsCopy.allow, in: host)
        await SwiftUIElements.mainQueueTurn()
        let during = actions
        let controls = Self.descendants(of: scroll).compactMap { $0 as? NSButton }
        let marked = controls.filter { $0.state == .on }.compactMap { $0.accessibilityLabel() }
        let enabled = controls.contains { $0.isEnabled && ($0.accessibilityLabel()?.hasPrefix("@member") == true) }
        let expected = accounts.suffix(2).map(\.name)
        host.rootView = failed
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        _ = SwiftUIElements.press(AgentsCopy.allow, in: host)
        await SwiftUIElements.mainQueueTurn()
        window.close()

        // Assert
        #expect(size.width == 520 && size.height < 640)
        #expect(during.isEmpty && actions == [.allow(approval.code, choice)])
        #expect(!enabled && expected.allSatisfy { marked.contains($0) })
        #expect(outputs.allSatisfy { RenderedText.contains(AgentsCopy.approvalSaving, in: RenderedText.texts(in: $0.sidecar)) })
    }

    /// An offscreen 640 pt parent presents the review at its measured size.
    private static func window(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 640), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return window
    }

    /// The shipped view, in the four applicable appearances.
    private static func render(_ view: some View, state: String, in folder: RenderRunFolder) throws -> [RenderOutput] {
        try [RenderSet.a, .c].flatMap { set in
            try set.appearances.map { appearance in
                try SecurityRender.render(
                    view.environment(\.fabricContrast, set.contrast == .high ? .increased : .standard),
                    surface: "c-settings-review", state: state, appearance: appearance, contrast: set.contrast, into: folder)
            }
        }
    }

    /// The views mounted by the scroll region.
    private static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
