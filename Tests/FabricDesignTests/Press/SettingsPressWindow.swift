import AppKit
import FabricComponents
import FabricTestHarness
import FabricUI
import FabricPresentation
import SwiftUI

/// The Settings window as the app lays it out, in a borderless window that is never shown, showing one pane.
@MainActor
final class SettingsPressWindow {
    /// The window.
    let window: NSWindow
    /// The window's navigation.
    let settings: SettingsModel
    /// Its content.
    private let modal: SettingsModalController

    /// A window on `pane` of `account`, its rows from `rows`.
    init(account: SettingsAccount, pane: SettingsPane, rows: @escaping (SettingsModel) -> SettingsPaneBody) {
        let settings = SettingsModel()
        self.settings = settings
        settings.showAccounts([account])
        settings.select(pane)
        let content = SettingsColumnContent { _ in rows(settings) }
        let columns = SettingsColumnsController(model: settings, content: content, addAccount: {})
        modal = SettingsModalController(columns: columns) {}
        let size = NSSize(width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = modal
        window.setContentSize(size)
        layout()
    }

    /// Lays the window out again after a change of its models.
    func layout() {
        WindowRenderer.settle(window, modal.view)
    }

    /// The first element labelled `label`, in tree order.
    func element(labelled label: String) -> AnyObject? {
        AgentsPanePressTests.element(labelled: label, in: window)
    }

    /// The labels and values of every element VoiceOver reaches in the window, in tree order, then the texts its SwiftUI
    /// content draws (a failure's evidence).
    func labels() -> [String] {
        guard let root = window.contentView else {
            return []
        }
        var pending: [AnyObject] = AgentsPanePressTests.hosts(under: root).flatMap { ($0.accessibilityChildren() ?? []).map { $0 as AnyObject } }
        var found: [String] = []
        var visited = 0
        while !pending.isEmpty, visited < AgentsPanePressTests.elementLimit {
            let node = pending.removeFirst()
            visited += 1
            if let label = node.accessibilityLabel?() ?? nil, !label.isEmpty {
                found.append(label)
            }
            if let value = (node as? any NSAccessibilityProtocol)?.accessibilityValue() as? String, !value.isEmpty {
                found.append("value: " + value)
            }
            pending.insert(contentsOf: ((node.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }, at: 0)
        }
        // Plain SwiftUI text reaches the element walk only while an assistive client is running; the drawn-text reader
        // reads it in every process.
        return found + DrawnTextReader.strings(of: window).filter { !found.contains($0) }
    }

    /// Whether an element of the window is labelled `text` or holds it as its value.
    func shows(_ text: String) -> Bool {
        let found = labels()
        return found.contains(text) || found.contains("value: " + text) || DrawnTextReader.texts(of: window).contains { $0.text == text }
    }

    /// Presses the first element labelled `label` as VoiceOver does; whether it took the press.
    func press(_ label: String) -> Bool {
        AgentsPanePressTests.press(element(labelled: label))
    }

    /// Closes the window.
    func close() {
        window.close()
    }
}

/// A file chooser that chooses nothing.
struct NoFiles: FileChoosing {
    /// Nothing.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// Nothing.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// Nothing.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }
}
