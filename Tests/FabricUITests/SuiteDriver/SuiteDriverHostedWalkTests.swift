import AppKit
import FabricPlatform
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The acceptance driver's in-app walk enters SwiftUI-hosted content as an outside client does: once the first request
/// for the tree has told the application an assistive client reads it and waited for SwiftUI's tree (`prepare`, as
/// VoiceOver tells an app), Fabric's pop-up row
/// hosted in SwiftUI (`PrefsPopUpRow`, the Settings panes' and the Agents approval sheet's Access menu) is reached
/// from its window with the label SwiftUI gives it, and its menu is read and picked without being shown, which changes
/// the row's binding as a person's pick does. The window is built deferred and never ordered on screen.
@Suite
@MainActor
struct SuiteDriverHostedWalkTests {
    /// The walk from the window reaches the hosted pop-up, and picking its second item sets the selection to 1.
    @Test func aHostedPopUpIsReachedAndPickedWithoutShowingItsMenu() async throws {
        // Arrange
        let chosen = Chosen()
        let row = PrefsPopUpRow("Access", items: ["Read Only", "Read and Send"], selection: Binding(get: { chosen.index }, set: { chosen.index = $0 }))
        let host = NSHostingView(rootView: row)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        let start = try #require(AccessibilityElement(window))

        SuiteDriverCommands.announced = false

        // Act
        let waited = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }
        let built = SuiteDriverCommands.hostedTreesBuilt(in: NSApplication.shared)
        var found: [AccessibilityElement] = []
        SuiteDriverCommands.walk([start], depth: 60) { node in
            if node.element.role == "AXPopUpButton" {
                found.append(node.element)
            }
            return true
        }
        let popUp = try #require(found.first)
        let menu = try #require(MenuCapture.menu(of: popUp, in: [window]))
        MenuCapture.validate(menu)
        let titles = menu.items.map(\.title)
        menu.performActionForItem(at: 1)

        // Assert
        #expect(SuiteDriverCommands.announced)
        #expect(built, "SwiftUI's tree after \(waited) turns")
        #expect(found.count == 1)
        #expect(popUp.label == "Access")
        #expect(titles == ["Read Only", "Read and Send"])
        #expect(chosen.index == 1)
    }
}

/// The selection the hosted row writes.
@MainActor
private final class Chosen {
    /// The chosen item's index.
    var index = 0
}
