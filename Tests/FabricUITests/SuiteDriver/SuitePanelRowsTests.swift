import AppKit
@testable import FabricPlatform
import Foundation
import Testing

/// The in-app recorder's read of the search suggestions panel (`SuiteRows.panels`, in every `rows-record` tick), which
/// the real-app row H21 reads at every frame while a word is typed: a shown view with the list role and the label
/// "Search suggestions" is a panel; its rows are the views in it with the row role that show, read with their label
/// and frame in the window, in the panel's order, a row inside a row not read apart; a hidden panel or row is not read.
/// The panels are built here as both of the app's panels mark their rows (the role and a spoken label), in a window of
/// the test's own that is never shown; other suites' windows are told apart by this window's number.
@MainActor
@Suite(.serialized)
struct SuitePanelRowsTests {
    /// A view with `role` and `label`, `height` tall at `y`.
    static func element(_ role: NSAccessibility.Role, _ label: String, y: CGFloat, height: CGFloat = 24) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: y, width: 200, height: height))
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(role)
        view.setAccessibilityLabel(label)
        return view
    }

    /// The panel objects of `out`'s ticks (the recorder's JSON lines) in `window`.
    static func panels(_ out: String, in window: NSWindow) -> [[[String: Any]]] {
        out.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.map { tick in
            ((tick["panels"] as? [[String: Any]]) ?? []).filter { ($0["window"] as? Int) == window.windowNumber }
        }
    }

    /// The row labels of a tick's panels.
    static func labels(_ panels: [[String: Any]]) -> [[String]] {
        panels.map { (($0["rows"] as? [[String: Any]]) ?? []).map { ($0["label"] as? String) ?? "?" } }
    }

    @Test func aRecordingReadsThePanelsShownRowsAtEachTick() throws {
        // Arrange
        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let panel = Self.element(.list, "Search suggestions", y: 0, height: 200)
        let first = Self.element(.row, "Planning, conversation", y: 40)
        let second = Self.element(.row, "plan, Search messages, conversations and files", y: 120)
        let nested = Self.element(.row, "inside the second row", y: 0)
        let hidden = Self.element(.row, "a hidden row", y: 90)
        hidden.isHidden = true
        let group = NSView(frame: NSRect(x: 0, y: 100, width: 200, height: 70))
        panel.addSubview(group)
        group.addSubview(first)
        panel.addSubview(second)
        second.addSubview(nested)
        panel.addSubview(hidden)
        let other = Self.element(.list, "Something else", y: 0)
        other.addSubview(Self.element(.row, "not a panel's row", y: 0))
        window.contentView?.addSubview(panel)
        window.contentView?.addSubview(other)
        let answer = { (argv: [String]) in
            SuiteDriverCommands.answer(argv, pid: ProcessInfo.processInfo.processIdentifier) { NSApplication.shared }.answer
        }

        // Act
        _ = answer(["rows-record", pid, "start"])
        SuiteRows.tick()
        panel.isHidden = true
        SuiteRows.tick()
        panel.isHidden = false
        first.removeFromSuperview()
        SuiteRows.tick()
        let stopped = answer(["rows-record", pid, "stop"])

        // Assert
        let ticks = Self.panels(stopped.out, in: window)
        #expect(ticks.map(Self.labels) == [
            [["Planning, conversation", "plan, Search messages, conversations and files"]],
            [["Planning, conversation", "plan, Search messages, conversations and files"]],
            [],
            [["plan, Search messages, conversations and files"]],
        ], "the ticks read \(ticks.map(Self.labels))")
        let frame = ((ticks.first?.first?["rows"] as? [[String: Any]])?.first?["frame"] as? [Double]) ?? []
        #expect(frame == [0, 140, 200, 24], "the first row's frame in the window reads \(frame)")
        #expect(!SuiteRows.isRecording)
    }
}
