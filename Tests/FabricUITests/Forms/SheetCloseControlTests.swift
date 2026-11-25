import AppKit
import FabricPlatform
import SwiftUI
import Testing

@testable import FabricUI

/// A sheet's close control in the title row (C67): it is there while the sheet can be closed, and while a step cannot be
/// left (Deactivate's running erase) no live-looking × that does nothing is offered (C-168).
@MainActor
struct SheetCloseControlTests {
    /// The title row offers Close to VoiceOver only while the sheet can be closed.
    @Test(arguments: [true, false])
    func theCloseControlIsOfferedOnlyWhileTheSheetCanClose(allowsClose: Bool) async {
        // Arrange
        let sheet = FormSheet("Deactivate account", size: .compact, allowsClose: allowsClose, close: {}) {
            Text("Erasing your messages…")
        } footer: {
            EmptyView()
        }
        let host = NSHostingView(rootView: sheet)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }

        // Act
        var buttons: [String] = []
        if let start = AccessibilityElement(window) {
            SuiteDriverCommands.walk([start], depth: 40) { node in
                if node.element.role == "AXButton" {
                    buttons.append(contentsOf: node.element.labels)
                }
                return true
            }
        }
        window.close()

        // Assert
        #expect(buttons.contains("Close") == allowsClose, "\(buttons)")
    }
}
