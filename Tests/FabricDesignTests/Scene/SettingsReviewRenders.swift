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
                try SecurityRender.render(view, surface: "c-settings-review", state: state, appearance: appearance, contrast: set.contrast, into: folder)
            }
        }
    }

    /// The views mounted by the scroll region.
    private static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
