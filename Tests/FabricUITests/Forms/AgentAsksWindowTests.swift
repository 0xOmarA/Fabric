import AppKit
import FabricTestViews
import FabricUI
import Foundation
import Synchronization
import SwiftUI
import Testing

/// Settings › Agents' asks in the window (owner's rule: a program asks before it does what other people see): the
/// approval sheet offers the six ask options under Read and Send, each on; an approved app's section shows them as its
/// grants hold them and a click asks for that one change. (The ask card and the activity sheet, whose SwiftUI elements
/// exist only while an assistive client asks for them, are pressed and read in the design suite's
/// `AgentAsksPressTests`.)
@MainActor
@Suite(.serialized)
struct AgentAsksWindowTests {
    /// Under Read Only the sheet shows no ask option; under Read and Send it shows the six, each ticked.
    @Test func approvalSheetOffersEveryAskOnUnderReadAndSend() throws {
        // Arrange
        let hosted = AgentApprovalSheetTests.host(AgentApprovalSheetTests.approval(icon: .genericExecutable, readOnlyTakesFiles: false, readAndSendTakesFiles: false))
        let before = Self.asks(in: hosted.view)

        // Act
        try AgentApprovalSheetTests.chooseReadAndSend(in: hosted)
        let after = Self.asks(in: hosted.view)
        hosted.window.close()

        // Assert
        #expect(before.isEmpty)
        #expect(after.map(\.title) == AgentAsk.allCases.map(\.title))
        #expect(after.allSatisfy { $0.state == .on })
    }

    /// An approved app with Read and Send shows its asks as its grants hold them (renaming off here), and a click on
    /// the renaming option asks for exactly that change; an app with Read Only shows none.
    @Test func appSectionShowsItsAsksAndAClickChangesOne() throws {
        // Arrange
        let performed = Mutex<[AgentsAction]>([])
        let row = AgentAppRow(id: "c1", name: "Claude Code", status: AgentsCopy.canReadAndSend)
        let detail = AgentAppDetail(signer: "Anthropic", scope: .readAndSend, accounts: ["@ava:example.org"], approved: nil, lastUsed: nil, notAsked: [.renaming])
        let readOnly = AgentAppDetail(signer: "Anthropic", scope: .readOnly, accounts: ["@ava:example.org"], approved: nil, lastUsed: nil)
        let section = Self.host(AgentAppSection(app: row, detail: detail, failed: false) { action in performed.withLock { $0.append(action) } })
        let readOnlySection = Self.host(AgentAppSection(app: row, detail: readOnly, failed: false) { _ in })
        let shown = Self.asks(in: section.view)

        // Act
        let renaming = try #require(shown.first { $0.title == AgentsCopy.askRenaming }?.button)
        renaming.state = .on
        _ = renaming.sendAction(renaming.action, to: renaming.target)
        section.view.layoutSubtreeIfNeeded()
        let readOnlyAsks = Self.asks(in: readOnlySection.view)
        section.window.close()
        readOnlySection.window.close()

        // Assert
        #expect(shown.map(\.title) == AgentAsk.allCases.map(\.title))
        #expect(shown.map(\.state) == AgentAsk.allCases.map { $0 == .renaming ? .off : .on })
        #expect(performed.withLock { $0 } == [.setAsk("c1", .renaming, true)])
        #expect(readOnlyAsks.isEmpty)
    }

    /// `view` hosted in a borderless window that is never shown, laid out at a fixed size.
    static func host(_ view: some View) -> HostedSheet {
        let host = NSHostingView(rootView: view.frame(width: 720, height: 600))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 720, height: 600))
        host.layoutSubtreeIfNeeded()
        return HostedSheet(view: host, window: window)
    }

    /// The ask option checkboxes under `root`, in order, each with its title (its accessibility label) and state.
    static func asks(in root: NSView) -> [AskBox] {
        root.layoutSubtreeIfNeeded()
        let titles = Set(AgentAsk.allCases.map(\.title))
        return TestViews.descendants(NSButton.self, of: root).compactMap { button in
            guard let label = button.accessibilityLabel(), titles.contains(label) else {
                return nil
            }
            return AskBox(title: label, state: button.state, button: button)
        }
    }
}

/// One ask checkbox as a test reads it.
@MainActor
struct AskBox {
    /// Its title.
    let title: String
    /// Its state.
    let state: NSControl.StateValue
    /// The checkbox.
    let button: NSButton
}
