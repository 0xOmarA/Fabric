internal import ApplicationServices
internal import Foundation

/// Do Not Disturb through Control Center, the only interface that switches a Focus without a shortcut or a private API
/// (PN-M6).
///
/// Control Center is opened by pressing its menu-bar extra in the `ControlCenter` process; the Focus module is the
/// toggle whose identifier or label names Focus or Do Not Disturb, and its value is the Focus state. Control Center is
/// closed again (its extra pressed a second time, Escape if it stays open) on every path.
enum ControlCenterUI {
    /// Control Center's bundle identifier.
    static let bundleIdentifier = "com.apple.controlcenter"

    /// Switches Do Not Disturb to `desired`, reporting the state before and after.
    static func setFocus(_ desired: SwitchState, deadline: Deadline) -> SwitchOutcome {
        guard let process = AXNode.application(bundleIdentifier: bundleIdentifier) else {
            return .unreadable("Control Center (not running)")
        }
        let extras = process.node("AXExtrasMenuBar")?.children ?? []
        let item = extras.first { node in
            (node.identifier ?? "") == "com.apple.menuextra.controlcenter"
                || node.ownTexts.contains { TextMatch.equals($0, "Control Center") }
        }
        guard let item, item.perform("AXPress") == .success else {
            return .unreadable("the Control Center menu-bar item")
        }
        defer { close(item, of: process) }
        let toggle = deadline.capped(atMilliseconds: 4000).poll { focusToggle(in: process) }
        guard let toggle else {
            return .unreadable("the Focus module of Control Center")
        }
        return SystemSettingsUI.set(SettingsRow(name: "Focus", container: toggle, toggle: toggle), to: desired, deadline: deadline)
    }

    /// The Focus toggle in Control Center's open window.
    private static func focusToggle(in process: AXNode) -> AXNode? {
        process.windows.flatMap { $0.descendants(maxDepth: 10, limit: 1500) }.first { node in
            let named = (node.identifier ?? "").localizedStandardContains("focus")
                || node.ownTexts.contains { TextMatch.contains($0, "Focus") || TextMatch.contains($0, "Do Not Disturb") }
            return named && node.switchState != nil && ["AXCheckBox", "AXButton", "AXToggle"].contains(node.role ?? "")
        }
    }

    /// Closes Control Center: its extra again, then Escape if a window remains.
    private static func close(_ item: AXNode, of process: AXNode) {
        _ = item.perform("AXPress")
        Deadline.spin(for: .milliseconds(300))
        if !process.windows.isEmpty {
            KeyboardEvents.pressEscape()
        }
    }
}
