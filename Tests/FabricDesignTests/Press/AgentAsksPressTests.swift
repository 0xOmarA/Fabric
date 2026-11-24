import AppKit
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings › Agents' ask card and activity sheet as VoiceOver reads and presses them (AA 4.7, 11; DESIGN.md 3.24.13),
/// with the enhanced interface on as the renders turn it on (`DrawnTextReader.enable`): the card reads what a program
/// asks, its rows and when it lapses with nothing done, and its Allow and Don't Allow answer that ask; the activity
/// sheet gives assistive tools every row it lists, not only the dozen on screen (row F5 read only those of a lazy list).
@MainActor
@Suite(.serialized)
struct AgentAsksPressTests {
    /// The card reads the sentence, each labelled row and the lapse line; Allow answers the ask allowed and Don't Allow
    /// refused.
    @Test func askCardReadsTheAskAndItsButtonsAnswerIt() throws {
        // Arrange
        DrawnTextReader.enable()
        let performed = PerformedActions()
        let lapses = Date(timeIntervalSince1970: 1_800_000_000)
        let step = AgentPendingStep(
            id: "0a0b", account: "aaaa", sentence: "Claude Code wants to rename a conversation.",
            rows: [AgentStepLine(label: "Conversation", value: "Plans"), AgentStepLine(label: "New value", value: "Q4 plans")], stepLine: nil, lapses: lapses)
        let window = Self.window(AgentStepsSection(steps: [step], failed: false) { performed.actions.append($0) })
        let labels = Self.labels(in: window)

        // Act
        let allowed = AgentsPanePressTests.press(AgentsPanePressTests.element(labelled: AgentStepsCopy.allow, in: window))
        let refused = AgentsPanePressTests.press(AgentsPanePressTests.element(labelled: AgentStepsCopy.dontAllow, in: window))
        window.close()

        // Assert
        #expect(labels.contains { $0.contains("Claude Code wants to rename a conversation.") })
        #expect(labels.contains { $0.contains("Q4 plans") })
        #expect(labels.contains { $0.contains("If you don't answer by") }, "\(labels)")
        #expect(allowed && refused)
        #expect(performed.actions == [.answerStep("0a0b", account: "aaaa", allow: true), .answerStep("0a0b", account: "aaaa", allow: false)])
    }

    /// With 40 rows, more than the table shows at once, the sheet gives assistive tools all 40.
    @Test func activitySheetGivesEveryRowToAssistiveTools() {
        // Arrange
        DrawnTextReader.enable()
        let entries = (1...40).map { index in
            AgentActivityEntry(
                id: Int64(index), at: nil, app: "Claude Code", account: "@ava:example.org", action: "Read Messages", conversation: "Room \(index)",
                result: "Done")
        }
        var facts = AgentsFacts(access: .known(true), apps: .listed([]), helperPath: DesignScene.agentHelperPath)
        facts.activity = AgentActivityFacts(filter: nil, apps: [], rows: .listed(entries, more: false))
        let window = Self.window(AgentActivitySheet(model: AgentsPaneModel(facts: facts) { _ in }))

        // Act
        let rows = Self.labels(in: window).filter { $0.hasPrefix("Time:") }
        window.close()

        // Assert
        #expect(rows.count == 40)
        #expect(rows.contains { $0.contains("Room 40,") })
        #expect(rows.contains { $0.contains("Room 1,") })
    }

    /// Selecting a fresh filter replaces the old page and its Show More button with one waiting line.
    @Test(arguments: DesignAppearance.allCases)
    func changingAppShowsOnlyTheWaitingState(appearance: DesignAppearance) {
        // Arrange
        DrawnTextReader.enable()
        let entry = AgentActivityEntry(
            id: 14, at: nil, app: "First App", account: "Test Account", action: "Read Messages",
            conversation: "Previously visible room", result: "Done")
        let apps = [AgentActivityApp(id: "first", name: "First App"), AgentActivityApp(id: "second", name: "Second App")]
        let known = AgentAppRow(id: "second", name: "Second App", status: AgentsCopy.canRead)
        var facts = AgentsFacts(access: .known(true), apps: .listed([known]), helperPath: DesignScene.agentHelperPath)
        facts.activity = AgentActivityFacts(filter: "first", apps: apps, rows: .listed([entry], more: true))
        let oldPage = Self.window(AgentActivitySheet(model: AgentsPaneModel(facts: facts) { _ in }))
        oldPage.appearance = appearance.appearance

        // Act
        facts.activity = AgentActivityFacts(filter: "second", apps: Array(apps.prefix(1)), rows: .reading)
        let waiting = Self.window(AgentActivitySheet(model: AgentsPaneModel(facts: facts) { _ in }))
        waiting.appearance = appearance.appearance
        let oldLabels = Self.labels(in: oldPage)
        let waitingLabels = Self.labels(in: waiting)
        oldPage.close()
        waiting.close()

        // Assert
        #expect(oldLabels.contains { $0.contains("Previously visible room") })
        #expect(oldLabels.contains(AgentActivityCopy.showMore))
        #expect(waitingLabels.contains(AgentActivityCopy.reading), "\(waitingLabels)")
        #expect(waitingLabels.contains("Second App"), "\(waitingLabels)")
        #expect(!waitingLabels.contains { $0.contains("Previously visible room") || $0 == AgentActivityCopy.showMore })
    }

    /// `view` in a borderless window that is never shown, laid out.
    static func window(_ view: some View) -> NSWindow {
        let host = NSHostingView(rootView: view.frame(width: 720, height: 600))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    /// Every label, title and value VoiceOver reaches in `window`'s SwiftUI content, in tree order, then the texts its
    /// SwiftUI content draws.
    static func labels(in window: NSWindow) -> [String] {
        guard let root = window.contentView else {
            return []
        }
        var pending: [AnyObject] = AgentsPanePressTests.hosts(under: root).flatMap { ($0.accessibilityChildren() ?? []).map { $0 as AnyObject } }
        var labels: [String] = []
        var visited = 0
        while !pending.isEmpty, visited < AgentsPanePressTests.elementLimit {
            let node = pending.removeFirst()
            visited += 1
            if let label = node.accessibilityLabel?() ?? nil, !label.isEmpty {
                labels.append(label)
            }
            // Static text carries its words as its value.
            if let title = node.accessibilityTitle?() ?? nil, !title.isEmpty {
                labels.append(title)
            }
            // Static text and value rows carry their words as their value.
            if let element = node as? any NSAccessibilityProtocol, let value = element.accessibilityValue() as? String, !value.isEmpty {
                labels.append(value)
            }
            pending.insert(contentsOf: ((node.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }, at: 0)
        }
        // Plain SwiftUI text reaches the element walk only while an assistive client is running; the drawn-text reader
        // reads it in every process.
        return labels + DrawnTextReader.strings(of: window).filter { !labels.contains($0) }
    }
}
