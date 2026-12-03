import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
@testable import FabricUI
import FabricWork
import SwiftUI
import Testing

/// Settings › Agents pressed the way VoiceOver presses it (AA 4.4 step 7; DESIGN.md 3.24.13): a card row is chosen by
/// its own press, without the notice that names a request, and the chosen row's Review… opens the approval sheet. The
/// pane is SwiftUI, whose accessibility elements exist only while an assistive client asks for the enhanced interface,
/// which this process turns on as its renders do (`DrawnTextReader.enable`), so the press reaches the row's own action
/// and a row that lost it fails here. The suite has the design target's `Press` folder to itself: its area in
/// scripts/area-map.json names the pane's and the Settings composition's folders, so a change to either runs it under
/// `scripts/test.sh affected`, though `all` and the health run leave the design suite out (DESIGN.md 5.4).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentsPanePressTests {
    /// In the pane alone: pressing a waiting request's row chooses it and pressing an approved app's row chooses that;
    /// with nothing chosen there is no Review…, and the chosen request's Review… opens its approval sheet.
    @Test func pressingARowChoosesItAndItsReviewOpensTheSheet() throws {
        // Arrange
        DrawnTextReader.enable()
        let waiting = AgentAppRow(id: Self.code, name: "Claude Code", status: AgentsCopy.waiting, request: Self.code)
        let approved = AgentAppRow(id: "ab12", name: "Claude Desktop", status: AgentsCopy.canRead)
        let facts = AgentsFacts(access: .known(true), apps: .listed([waiting, approved]), helperPath: DesignScene.agentHelperPath)
        let performed = PerformedActions()
        let model = AgentsPaneModel(facts: facts) { performed.actions.append($0) }
        let host = NSHostingView(rootView: AgentsPane(model: model))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 640), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let reviewBefore = Self.element(labelled: AgentsCopy.review, in: window)

        // Act
        let pressedWaiting = Self.press(Self.element(labelled: AgentsCopy.rowLabel(waiting), in: window))
        let pressedApproved = Self.press(Self.element(labelled: AgentsCopy.rowLabel(approved), in: window))
        let chosen = performed.actions
        var withChoice = facts
        withChoice.selectedRequest = Self.code
        model.show(withChoice)
        host.layoutSubtreeIfNeeded()
        performed.actions = []
        let pressedReview = Self.press(Self.element(labelled: AgentsCopy.review, in: window))
        let reviewed = performed.actions
        window.close()

        // Assert
        #expect(reviewBefore == nil)
        #expect(pressedWaiting && pressedApproved)
        #expect(chosen == [.choose(Self.code), .choose(approved.id)])
        #expect(pressedReview)
        #expect(reviewed == [.review(Self.code)])
    }

    /// In the composed app's Settings window, opened on Agents from the menu with no notice: the waiting request is
    /// listed with no Review…; pressing its row chooses it through the composition, Review… appears, and pressing it
    /// opens the request's approval sheet.
    @Test func composedSettingsChoosesTheWaitingRowByItsPress() async throws {
        // Arrange
        DrawnTextReader.enable()

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let process = try #require(scene.composition.process)
            try await Self.record(in: process, for: corpus.session.surface.key)
            let window = try await SettingsRenders.open(.agents(request: nil), in: scene)
            let agents = try #require(scene.composition.window?.settings?.panes.agents)
            try await scene.settle("the waiting request in the card") { agents.facts.pendingRequests == 1 && agents.facts.enabled }
            window.contentView?.layoutSubtreeIfNeeded()
            let reviewBefore = Self.element(labelled: AgentsCopy.review, in: window) != nil
            let row = try #require(Self.element(labelled: AgentsCopy.rowLabel(Self.waitingRow), in: window))
            await scene.operate("scene.pressRow") { _ = Self.press(row) }
            try await scene.settle("the pressed row chosen") { agents.facts.selectedRequest == Self.code }
            window.contentView?.layoutSubtreeIfNeeded()
            let review = try #require(Self.element(labelled: AgentsCopy.review, in: window))
            await scene.operate("scene.pressReview") { _ = Self.press(review) }
            try await scene.settle("the approval sheet") { agents.facts.approval != nil }
            return PressOutcome(reviewBefore: reviewBefore, selected: agents.facts.selectedRequest, sheet: agents.facts.approval?.code)
        }

        // Assert
        #expect(run.value.reviewBefore == false)
        #expect(run.value.selected == Self.code)
        #expect(run.value.sheet == Self.code)
    }

    /// The request's code.
    static let code = "K7Q-42F"

    /// The waiting request's row as the card lists it.
    static let waitingRow = AgentAppRow(id: code, name: "Claude Code", status: AgentsCopy.waiting, request: code)

    /// Records Claude Code's request for `account` in `process`'s `agent.sqlite`, MAC'd under the account's sealing key as
    /// the agent writes it, and the catalog a running agent publishes.
    static func record(in process: AppProcess, for account: AccountKey) async throws {
        let identity = ClientIdentity(
            code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: .commandLineAgent,
            displayName: "Claude Code", iconPath: nil)
        let fields = AccessRequestFields(
            identity: identity, teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode(code)), activationHash: Array(repeating: 7, count: 32))
        let keys = [AccessKeyring(account: account, source: CustodianAccessSealing(custodian: process.environment.custodian))]
        try await process.agentStore.recordAccessRequest(fields, macs: fields.macs(under: keys))
        let digest = try #require(CatalogDigest(bytes: Array(repeating: 3, count: 32)))
        try await process.agentStore.publishCatalogSummary(
            CatalogSummary(
                digest: digest, build: BuildStamp(bytes: [1]),
                tools: [CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read], files: .noFiles, kind: .query)]))
    }

    /// The first element VoiceOver reaches in `window`'s SwiftUI content whose label is `label`, in tree order.
    static func element(labelled label: String, in window: NSWindow) -> AnyObject? {
        guard let root = window.contentView else {
            return nil
        }
        var pending: [AnyObject] = hosts(under: root).flatMap { ($0.accessibilityChildren() ?? []).map { $0 as AnyObject } }
        var visited = 0
        while !pending.isEmpty, visited < elementLimit {
            let node = pending.removeFirst()
            visited += 1
            if (node.accessibilityLabel?() ?? nil) == label {
                return node
            }
            pending.insert(contentsOf: ((node.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }, at: 0)
        }
        return nil
    }

    /// The most elements one search visits, far beyond any pane, so a cycle in an element tree cannot loop.
    static let elementLimit = 10_000

    /// Presses `element` as VoiceOver does; whether it took the press.
    static func press(_ element: AnyObject?) -> Bool {
        element?.accessibilityPerformPress?() == true
    }

    /// The SwiftUI hosting views under `root`, depth first.
    static func hosts(under root: NSView) -> [NSView] {
        (isHosting(root) ? [root] : []) + root.subviews.flatMap { hosts(under: $0) }
    }

    /// Whether `view` is a SwiftUI hosting view (`NSHostingView`, or a subclass of it).
    static func isHosting(_ view: NSView) -> Bool {
        var type: AnyClass? = Swift.type(of: view)
        while let current = type {
            if String(reflecting: current).hasPrefix("SwiftUI.NSHostingView<") {
                return true
            }
            type = class_getSuperclass(current)
        }
        return false
    }
}

/// The actions a hosted pane performed, in order.
@MainActor
final class PerformedActions {
    /// The actions.
    var actions: [AgentsAction] = []
}

/// What the composed scene saw: whether Review… showed before a row was chosen, the chosen row, and the sheet's code.
struct PressOutcome: Sendable {
    /// Whether Review… showed with nothing chosen.
    let reviewBefore: Bool
    /// The chosen row's id.
    let selected: String?
    /// The approval sheet's code, `nil` while none is shown.
    let sheet: String?
}
