import AppKit
import FabricComponents
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestTime
import SwiftUI
import Testing
@testable import FabricUI

/// The sheet over the main window that shows a new recovery key (C-429, DESIGN 3.24.6).
@MainActor
@Suite
struct RecoveryKeySheetFootTests {
    /// Mistake: the 'Your recovery key' sheet ended in about 85 pt of empty sheet under Later and I Saved It, so its
    /// buttons did not sit at its foot as on every other sheet (N28M-27). Set Up Recovery ended with a new key, the sheet
    /// hosted at its fitted size as the window hosts it: I Saved It's lower edge is the sheet's padding above the sheet's
    /// lower edge, both read from the accessibility tree (screen frames, from the bottom).
    @Test func laterAndISavedItSitAtTheSheetsFoot() async throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let key = "EsTd ZcyH 7jPi jDfF VpEL 8FsR YMve SFzu awS2 ZCBe KdiZ Kxht"
        let gateway = ScriptedSecurityGateway(returning: .completed(.recoveryKeyCreated(RecoveryKeyText(key))))
        let actions = SecurityActionModel(
            account: try AccountKey(String(repeating: "f", count: 32)), gateway: gateway, stages: UIAStageModel(time: time), time: time)
        actions.begin(.setUpRecovery(.randomKey))
        actions.confirm()
        await actions.settled()
        let controller = FormHosting.encryptionProgress(actions: actions, title: "Set Up Recovery") {}
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { window.close() }
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }

        // Act
        window.setContentSize(try #require(controller as? any SwiftUISheetSizing).sheetFittingSize)
        let saved = await Self.button(SecurityCopy.recoveryKeySaved, in: window)
        let sheet = AccessibilityElement(window)?.frame
        let foot = saved.flatMap { button in sheet.map { button.minY - $0.minY } }

        // Assert
        let gap = try #require(foot, "no I Saved It in the sheet, or no frame for the sheet")
        #expect(abs(gap - SheetShellMetrics.padding) < 1, "I Saved It ends \(gap) pt above the sheet's foot; sheet \(String(describing: sheet)), button \(String(describing: saved))")
    }

    /// The screen frame of the button named `name` in `window`, once its accessibility tree shows it, within 200 turns of
    /// the main queue.
    static func button(_ name: String, in window: NSWindow) async -> NSRect? {
        for _ in 0..<200 {
            window.contentView?.layoutSubtreeIfNeeded()
            if let frame = Self.frame(of: name, in: window) {
                return frame
            }
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { turn.resume() } }
        }
        return nil
    }

    /// The screen frame of the button named `name` in `window` now.
    static func frame(of name: String, in window: NSWindow) -> NSRect? {
        guard let start = AccessibilityElement(window) else {
            return nil
        }
        var found: NSRect?
        SuiteDriverCommands.walk([start], depth: 60) { node in
            if found == nil, node.element.role == "AXButton", node.element.labels.contains(name) {
                found = node.element.frame
            }
            return found == nil
        }
        return found
    }
}
