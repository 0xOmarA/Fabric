internal import ApplicationServices
internal import Foundation

/// The Focus module of Control Center, the only interface that switches a Focus without a shortcut or a private API
/// (PN-M6).
///
/// Control Center is opened by pressing its menu-bar extra in the `ControlCenter` process; the Focus module is the
/// toggle whose identifier or label names Focus or Do Not Disturb, its value is whether a Focus is active, and the
/// texts of the toggle and its container name the active Focus. Control Center is closed again (its extra pressed a
/// second time, Escape if it stays open) on every path.
enum ControlCenterUI {
    /// Control Center's bundle identifier.
    static let bundleIdentifier = "com.apple.controlcenter"

    /// Opens Control Center, hands its Focus module to `body` and closes Control Center afterwards. Every failure is
    /// `failed` or `timedOut`, never `notFound`, because Do Not Disturb always exists and `restoreAll` must not drop
    /// its entry.
    static func withFocusModule(deadline: Deadline, _ body: (FocusModule) -> DriverResult) -> DriverResult {
        guard let process = AXNode.application(bundleIdentifier: bundleIdentifier) else {
            return .failed(reason: "Control Center is not running")
        }
        let extras = process.node("AXExtrasMenuBar")?.children ?? []
        let item = extras.first { node in
            (node.identifier ?? "") == "com.apple.menuextra.controlcenter"
                || node.ownTexts.contains { TextMatch.equals($0, "Control Center") }
        }
        guard let item, item.perform("AXPress") == .success else {
            return .failed(reason: "the Control Center menu-bar item cannot be pressed")
        }
        defer { close(item, of: process) }
        let toggleDeadline = deadline.capped(atMilliseconds: 4000)
        guard let toggle = toggleDeadline.poll({ focusToggle(in: process, within: toggleDeadline) }) else {
            return .timedOut(stage: "waiting for the Focus module of Control Center")
        }
        return body(FocusModule(toggle: toggle))
    }

    /// The Focus toggle in Control Center's open window.
    private static func focusToggle(in process: AXNode, within deadline: Deadline) -> AXNode? {
        process.windows.lazy.flatMap { $0.descendants(maxDepth: 10, limit: 1500, within: deadline) }.first { node in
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

/// The Focus module of an open Control Center.
struct FocusModule {
    /// The toggle that switches the Focus.
    let toggle: AXNode

    /// Which Focus the module shows now.
    func reading(within deadline: Deadline) -> FocusReading {
        switch toggle.switchState {
        case nil:
            return .unreadable
        case .off:
            return .state(.off)
        case .on:
            let texts = toggle.allTexts(maxDepth: 3, within: deadline)
                + (toggle.parent?.allTexts(maxDepth: 3, within: deadline) ?? [])
            return texts.contains { TextMatch.contains($0, "Do Not Disturb") } ? .state(.doNotDisturb) : .otherFocus(texts)
        }
    }
}

/// What the Focus module shows.
enum FocusReading: Equatable {
    /// No Focus, or Do Not Disturb.
    case state(FocusState)
    /// A Focus other than Do Not Disturb is active; its texts are kept.
    case otherFocus([String])
    /// The toggle's value cannot be read.
    case unreadable
}
