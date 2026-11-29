import AppKit
import FabricComponents
import FabricPlatform
@testable import FabricUI
import Foundation
import SwiftUI
import Testing

/// What VoiceOver reads for the activity sheet's rows (AA 11; DESIGN.md 3.24.13): each row is one element whose label
/// names every column with its heading, in the table's order, and the reset row reads its sentence.
@Suite
struct AgentActivitySheetTests {
    /// A row reads Time, App, Action, Account, Conversation and Result with their headings; a row recorded without a
    /// time says so; the reset row reads its sentence alone.
    @Test func voiceOverReadsEachRowWithItsHeadings() throws {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let send = AgentActivityEntry(
            id: 9, at: nil, app: "Claude Code", account: "@ava:example.org", action: "Send a message", conversation: "Plans", result: "Done")
        let timed = AgentActivityEntry(
            id: 8, at: Date(timeIntervalSince1970: 1_767_000_000), app: "Claude Code", account: "@ava:example.org", action: "Read messages",
            conversation: "Plans", result: "Done 3 times")

        // Act
        let spokenSend = AgentActivityCopy.spoken(send, locale: locale)
        let spokenTimed = AgentActivityCopy.spoken(timed, locale: locale)
        let spokenReset = AgentActivityCopy.spoken(.reset(id: 1), locale: locale)
        let at = try #require(timed.at)

        // Assert
        #expect(spokenSend == "Time: Time not known, App: Claude Code, Action: Send a message, Account: @ava:example.org, Conversation: Plans, Result: Done")
        #expect(spokenTimed.hasPrefix("Time: \(AgentsCopy.time(at, locale: locale)), App: Claude Code, Action: Read messages"))
        #expect(spokenTimed.hasSuffix("Result: Done 3 times"))
        #expect(spokenReset == AgentActivityCopy.historyReset)
    }

    /// A long Matrix ID in Account or a long app name keeps its row one line high, as a short one is: the cell shows
    /// what fits and the rest on hover and to VoiceOver (V1N-4: "@visitor:example.o" over "rg", "An unsigned" over
    /// "program", every row two lines).
    @MainActor
    @Test func aLongAccountOrAppKeepsItsRowOneLineHigh() async throws {
        // Arrange
        let short = AgentActivityEntry(id: 2, at: nil, app: "Claude", account: "@ava:x.org", action: "Read", conversation: "Plans", result: "Done")
        let long = AgentActivityEntry(
            id: 1, at: nil, app: "An unsigned program", account: "@visitor:example.org", action: "Read", conversation: "Plans", result: "Done")
        let table = FormActivityTable(
            headings: ["Time", "App", "Account", "Action", "Conversation", "Result"], rows: [short, long], rule: .gray, hasMore: false,
            values: { ["—", $0.app, $0.account, $0.action, $0.conversation, $0.result] }, accessibleRow: { $0.app }
        ) { text, kind in
            PrefsText(text, role: kind == .heading ? .prefsLabel : .prefsDescription, colour: .fixed(AgentActivityCopy.ink(kind)))
        } reset: {
            EmptyView()
        } more: {
            EmptyView()
        }
        let host = NSHostingView(rootView: table.frame(width: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        AssistiveClient.announce()
        defer {
            AssistiveClient.withdraw()
            window.close()
        }
        _ = await VerificationStepsAccessibilityTests.treesBuilt(in: window)

        // Act
        var heights: [String: CGFloat] = [:]
        if let root = AccessibilityElement(window) {
            SuiteDriverCommands.walk([root], depth: 40) { node in
                if let frame = node.element.frame, [short.app, long.app].contains(node.element.label) {
                    heights[node.element.label] = frame.height
                }
                return true
            }
        }

        // Assert
        let shortHeight = try #require(heights[short.app], "\(heights)")
        let longHeight = try #require(heights[long.app], "\(heights)")
        #expect(abs(longHeight - shortHeight) < 1, "the long row is \(longHeight) pt high, the short one \(shortHeight) pt")
    }

    /// The table's columns hold the words a row usually has, in the type the sheet draws them in, within the sheet's
    /// width (N28L-23: in the render the time read 'Dec 29, 202…' and 'Time not kno…', Action 'Send a messa…' and Result
    /// 'Refused: not ap…'); the time keeps its year and time of day, and Account shows only while the rows name more
    /// than one account.
    @MainActor
    @Test func theTablesColumnsHoldTheirWords() {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let font = FabricFont.font(AgentActivityCopy.valueRole)
        let width = SheetShellSize.wideTable.width - 2 * SheetShellMetrics.padding
        let row = { (account: String) in
            AgentActivityEntry(id: 1, at: nil, app: "Claude Code", account: account, action: "Send a message", conversation: "Plans", result: "Done")
        }
        let oneAccount = [row("@noor:example.org"), row("@noor:example.org"), row(AgentActivityCopy.noAccount)]
        let twoAccounts = [row("@noor:example.org"), row("@ava:example.org")]
        let columns = FormActivityTableLayout.columns
        let measured = { (text: String) in ceil((text as NSString).size(withAttributes: [.font: font]).width) }

        // Act
        let time = AgentActivityCopy.cellTime(Date(timeIntervalSince1970: 1_767_000_000), locale: locale)
        let result = FormActivityTableLayout.resultWidth(in: width, showingAccount: AgentActivityCopy.showsAccount(oneAccount))

        // Assert
        #expect(time.contains("2025") && time.contains(":"), "\(time)")
        #expect(measured(time) <= columns[0], "'\(time)' needs \(measured(time)) pt of \(columns[0])")
        #expect(measured(AgentActivityCopy.noTime) <= columns[0])
        #expect(measured("Send a message") <= columns[3])
        #expect(measured("Refused: not approved") <= result, "Result is \(result) pt")
        #expect(!AgentActivityCopy.showsAccount(oneAccount))
        #expect(AgentActivityCopy.showsAccount(twoAccounts))
    }

    /// A row whose conversation the sheet can open draws that conversation as a link, in link ink; a row with nothing to
    /// open draws it as the words beside it (C-279: 'Agent Room' read like Action and Result, nothing showed it opens).
    @MainActor
    @Test func anOpenableConversationIsDrawnAsALink() async throws {
        // Arrange
        let openable = AgentActivityEntry(id: 2, at: nil, app: "Claude", account: "@ava:x.org", action: "Read", conversation: "Agent Room", result: "Done")
        let plain = AgentActivityEntry(id: 1, at: nil, app: "Claude", account: "@ava:x.org", action: "Read", conversation: "No Room", result: "Done")
        var kinds: [String: FormActivityCell] = [:]
        let table = FormActivityTable(
            headings: ["Time", "App", "Account", "Action", "Conversation", "Result"], rows: [openable, plain], rule: .gray, hasMore: false,
            values: { ["—", $0.app, $0.account, $0.action, $0.conversation, $0.result] }, accessibleRow: { $0.conversation },
            open: { entry in entry.id == 2 ? {} : nil }, openTitle: "Show in Conversation"
        ) { text, kind in
            kinds[text] = kind
            return Text(text)
        } reset: {
            EmptyView()
        } more: {
            EmptyView()
        }
        let host = NSHostingView(rootView: table.frame(width: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        // Act
        host.layoutSubtreeIfNeeded()

        // Assert
        #expect(kinds["Agent Room"] == .link, "\(kinds)")
        #expect(kinds["No Room"] == .value, "\(kinds)")
        #expect(kinds["Conversation"] == .heading, "\(kinds)")
        #expect(AgentActivityCopy.ink(.link) == .link && AgentActivityCopy.ink(.value) != .link)
    }
}
