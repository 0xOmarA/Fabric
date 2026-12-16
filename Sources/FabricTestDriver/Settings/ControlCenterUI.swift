internal import ApplicationServices
internal import FabricTestChannel
internal import Foundation

/// The Focus module of Control Center, the only interface that switches a Focus without a shortcut or a private API
/// (PN-M6).
///
/// Control Center is opened by pressing its menu-bar extra (found by `MenuExtras`, because macOS 27 no longer lists the
/// extras under `AXExtrasMenuBar`), unless its window is already shown. The Focus module is the toggle whose identifier
/// names the Focus modes (`controlcenter-focus-modes…`) or whose label names Focus or Do Not Disturb; its "show
/// details" action lists every Focus as a toggle labelled with the Focus's name, "Do Not Disturb" among them, each on
/// while that Focus is active. Control Center is closed again on every path: its extra pressed a second time, then the
/// cancel action of a window that stays open. No key is posted: a key would go to whichever app has the person's focus.
enum ControlCenterUI {
    /// Control Center's bundle identifier.
    static let bundleIdentifier = "com.apple.controlcenter"

    /// The identifier of Control Center's menu-bar extra.
    static let menuExtra = "com.apple.menuextra.controlcenter"

    /// The label of the Do Not Disturb toggle in the Focus list.
    static let doNotDisturb = "Do Not Disturb"

    /// Opens Control Center and the Focus list, hands the list to `body` and closes Control Center afterwards. Every
    /// failure is `failed` or `timedOut`, never `notFound`, because Do Not Disturb always exists and `restoreAll` must
    /// not drop its entry. Control Center's panel takes the keyboard while it is open, so while the run asks for the
    /// built-in display (`SystemWindowGate`) it opens nothing and answers the gate's refusal.
    static func withFocusList(deadline: Deadline, _ body: (FocusList) -> DriverResult) -> DriverResult {
        if let refusal = SystemWindowGate.process.refusal(opening: "Control Center") {
            return refusal
        }
        guard let process = AXNode.application(bundleIdentifier: bundleIdentifier) else {
            return .failed(reason: "Control Center is not running")
        }
        if process.windows.isEmpty {
            guard let item = MenuExtras.item(menuExtra, within: deadline), item.perform("AXPress") == .success else {
                return .failed(reason: "the Control Center menu-bar item cannot be found or pressed")
            }
        }
        defer { close(process, within: deadline) }
        let moduleDeadline = deadline.capped(atMilliseconds: 4000)
        guard let module = moduleDeadline.poll({ focusModule(in: process, within: moduleDeadline) }) else {
            return .timedOut(stage: "waiting for the Focus module of Control Center")
        }
        guard let details = module.actions.first(where: { TextMatch.equals($0.title, "show details") }),
            module.perform(details.raw) == .success
        else {
            return .failed(reason: "the Focus module offers no details: \(module.actions.map(\.title))")
        }
        let listDeadline = deadline.capped(atMilliseconds: 4000)
        guard let list = listDeadline.poll({ FocusList.read(in: process, within: listDeadline) }) else {
            return .timedOut(stage: "waiting for the Focus list to show \(doNotDisturb)")
        }
        return body(list)
    }

    /// The Focus module in Control Center's open window.
    private static func focusModule(in process: AXNode, within deadline: Deadline) -> AXNode? {
        process.windows.lazy.flatMap { $0.descendants(maxDepth: 10, limit: 1500, within: deadline) }.first { node in
            let named = (node.identifier ?? "").hasPrefix("controlcenter-focus-modes")
                || node.ownTexts.contains { TextMatch.equals($0, "Focus") || TextMatch.equals($0, doNotDisturb) }
            return named && ["AXCheckBox", "AXButton", "AXToggle"].contains(node.role ?? "")
        }
    }

    /// Closes Control Center: its extra again while its window is shown, then `AXCancel` on each window that remains
    /// and offers it.
    private static func close(_ process: AXNode, within deadline: Deadline) {
        guard !process.windows.isEmpty else {
            return
        }
        _ = MenuExtras.item(menuExtra, within: deadline.capped(atMilliseconds: 2000)).map { $0.perform("AXPress") }
        _ = Deadline.after(milliseconds: 1000).poll { process.windows.isEmpty ? true : nil }
        process.windows.filter { $0.actionNames.contains("AXCancel") }.forEach { _ = $0.perform("AXCancel") }
    }
}

/// The Focus list of an open Control Center: one toggle per Focus, in the order shown.
struct FocusList {
    /// The toggles with the names they show.
    let modes: [FocusMode]

    /// The list in Control Center's window, read once; nothing while it does not show the Do Not Disturb toggle.
    static func read(in process: AXNode, within deadline: Deadline) -> FocusList? {
        let modes = process.windows.lazy.flatMap { $0.descendants(maxDepth: 10, limit: 1500, within: deadline) }
            .compactMap(FocusMode.init)
        let list = FocusList(modes: Array(modes))
        return list.doNotDisturb == nil ? nil : list
    }

    /// The Do Not Disturb toggle.
    var doNotDisturb: FocusMode? {
        modes.first { TextMatch.equals($0.name, ControlCenterUI.doNotDisturb) }
    }

    /// Which Focus the list shows now, read again from the toggles: the first toggle that is on is the active Focus
    /// (the duration choices macOS lists under an active Focus come after it).
    func reading() -> FocusReading {
        let states = modes.map { mode in mode.toggle.switchState.map { FocusModeState(name: mode.name, state: $0) } }
        guard states.allSatisfy({ $0 != nil }) else {
            return .unreadable
        }
        guard let active = states.compactMap({ $0 }).first(where: { $0.state == .on }) else {
            return .state(.off)
        }
        return TextMatch.equals(active.name, ControlCenterUI.doNotDisturb) ? .state(.doNotDisturb) : .otherFocus(active.name)
    }
}

/// One toggle of the Focus list.
struct FocusMode {
    /// The toggle.
    let toggle: AXNode
    /// The Focus it names (its label).
    let name: String

    /// The mode `node` is: a toggle offering "hide details", the action every entry of the open list carries.
    init?(_ node: AXNode) {
        guard node.role == "AXCheckBox", let name = node.label,
            node.actions.contains(where: { TextMatch.equals($0.title, "hide details") })
        else {
            return nil
        }
        toggle = node
        self.name = name
    }
}

/// A Focus's name with its toggle's state.
struct FocusModeState {
    /// The Focus.
    let name: String
    /// Whether it is on.
    let state: SwitchState
}

/// What the Focus list shows.
enum FocusReading: Equatable {
    /// No Focus, or Do Not Disturb.
    case state(FocusState)
    /// A Focus other than Do Not Disturb is active; its name is kept.
    case otherFocus(String)
    /// A toggle's value cannot be read.
    case unreadable
}
