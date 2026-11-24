import AppKit
import FabricPlatform
import FabricStrings
import SwiftUI
import Testing

@testable import FabricUI

/// Settings › Accessibility titles its one section with the choice it holds, as Camera and Text Size do: no second bold
/// label repeats it under the title, and no "Other display options" names a first section the pane never had (A106).
@MainActor
struct AccessibilityPaneSectionTests {
    /// The pane's first line is the choice's name, said once among its lines.
    @Test func theOneChoiceIsTheSectionTitle() async {
        // Arrange
        let model = SettingsLocalModel(values: .standard, actions: SettingsLocalActions(write: { _, _ in }, clearMediaCache: {}, openPrivacySettings: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AccessibilityPane(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        let title = L10n.settingsAllowAnimatedImages()
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }

        // Act
        let lines = Self.staticTexts(in: window)

        // Assert
        #expect(!lines.isEmpty, "the pane's lines were not read")
        #expect(lines.first == title, "\(lines)")
        #expect(lines.filter { $0 == title }.count == 1, "\(lines)")
        #expect(!lines.contains("Other display options"), "\(lines)")
    }

    /// The words of every static text in `window`, in the order an assistive tool reads them.
    static func staticTexts(in window: NSWindow) -> [String] {
        guard let root = window.contentView.flatMap(AccessibilityElement.init) else {
            return []
        }
        var texts: [String] = []
        SuiteDriverCommands.walk([root], depth: 40) { node in
            if node.element.role == "AXStaticText" {
                texts += node.element.labels
            }
            return true
        }
        return texts
    }
}
