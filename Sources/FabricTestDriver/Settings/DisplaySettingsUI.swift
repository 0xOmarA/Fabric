internal import AppKit
internal import FabricTestChannel

/// `setDisplaySetting`: the display settings the glass checks switch (DESIGN.md 2.9.11, 4.2 R15; CR-W14-56), each one
/// System Settings session that journals the value it finds before changing it and reads the new value back.
///
/// On macOS 27 Accessibility > Display shows "Increase contrast" and "Reduce transparency" as switches identified
/// `AX_INCREASE_CONTRAST` and `AX_REDUCE_TRANSPARENCY`; Appearance shows the Liquid Glass tint as a slider described
/// "Liquid Glass Tint Amount" (its minimum the clear end, its maximum the tinted end) and the sidebar icon size as the
/// pop-up button `SidebarIconSizePicker` ("Small", "Medium", "Large"). A control that is missing from a pane that
/// loaded is `failed`, never `notFound`, so `restoreAll` never drops one of these settings: the pane always exists.
enum DisplaySettingsUI {
    /// Accessibility > Display.
    static let displayPane = "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Display"
    /// Appearance.
    static let appearancePane = "x-apple.systempreferences:com.apple.Appearance-Settings.extension"
    /// The tint slider's description.
    static let glassTintDescription = "Liquid Glass Tint Amount"
    /// The sidebar icon size pop-up button's identifier.
    static let sidebarIconSizeIdentifier = "SidebarIconSizePicker"
    /// How close the slider's read-back value must be to the value asked for.
    static let tintTolerance = 0.001

    /// Journals the current value of `setting`'s control (unless `journal` is nil, as when restoring), sets it and reads
    /// it back.
    static func set(_ setting: DisplaySetting, deadline: Deadline, journal: SettingsJournal?) -> DriverResult {
        // A System Settings still quitting from the last command can swallow the pane's URL: start from none.
        SystemSettingsUI.quit()
        return switch setting {
        case .increaseContrast(let state):
            setSwitch(identifier: "AX_INCREASE_CONTRAST", label: "Increase contrast", to: state, as: DisplaySetting.increaseContrast, deadline: deadline, journal: journal)
        case .reduceTransparency(let state):
            setSwitch(identifier: "AX_REDUCE_TRANSPARENCY", label: "Reduce transparency", to: state, as: DisplaySetting.reduceTransparency, deadline: deadline, journal: journal)
        case .glassTint(let tint):
            setGlassTint(tint, deadline: deadline, journal: journal)
        case .sidebarIconSize(let size):
            setSidebarIconSize(size, deadline: deadline, journal: journal)
        }
    }

    /// One switch of Accessibility > Display.
    private static func setSwitch(
        identifier: String, label: String, to state: SwitchState, as value: @escaping (SwitchState) -> DisplaySetting, deadline: Deadline,
        journal: SettingsJournal?
    ) -> DriverResult {
        SystemSettingsUI.withPane(displayPane, deadline: deadline, readyWhen: { window, within in
            control(in: window, within: within) { $0.identifier == identifier } != nil
        }) { window in
            guard let toggle = control(in: window, within: deadline.capped(atMilliseconds: 6000), matching: { $0.identifier == identifier }) else {
                return .failed(reason: "Accessibility > Display has no switch \(identifier)")
            }
            guard let previous = toggle.switchState else {
                return .failed(reason: "the state of \(label) cannot be read")
            }
            if let failure = SettingsCommands.record(.display(setting: value(previous)), in: journal) {
                return failure
            }
            let outcome = SystemSettingsUI.set(toggle, named: label, to: state, deadline: deadline)
            guard case .changed(let before, let after) = outcome else {
                return outcome.failure ?? .failed(reason: "\(outcome)")
            }
            return .changed(change: SettingChange(previous: .display(setting: value(before)), current: .display(setting: value(after))))
        }
    }

    /// The Liquid Glass tint slider of Appearance: set through its value, else stepped with its increment and
    /// decrement actions, then read back.
    private static func setGlassTint(_ tint: GlassTint, deadline: Deadline, journal: SettingsJournal?) -> DriverResult {
        SystemSettingsUI.withPane(appearancePane, deadline: deadline, readyWhen: { window, within in
            control(in: window, within: within, matching: isTintSlider) != nil
        }) { window in
            guard let slider = control(in: window, within: deadline.capped(atMilliseconds: 6000), matching: isTintSlider),
                let reading = TintSlider(slider)
            else {
                return .failed(reason: "Appearance has no readable slider \(glassTintDescription)")
            }
            let previous = reading.tint
            if let failure = SettingsCommands.record(.display(setting: .glassTint(previous)), in: journal) {
                return failure
            }
            let target = reading.value(of: tint)
            guard target >= reading.minimum - tintTolerance, target <= reading.maximum + tintTolerance else {
                return .failed(reason: "\(tint) is outside the slider's range \(reading.minimum) to \(reading.maximum)")
            }
            if abs(reading.current - target) > tintTolerance {
                _ = slider.setNumber("AXValue", target)
                let settled = deadline.capped(atMilliseconds: 2000).poll { () -> Bool? in
                    guard let now = TintSlider(slider)?.current else {
                        return nil
                    }
                    return abs(now - target) <= tintTolerance ? true : nil
                }
                if settled == nil {
                    step(slider, toward: target, deadline: deadline)
                }
            }
            guard let after = TintSlider(slider), abs(after.current - target) <= tintTolerance else {
                return .timedOut(stage: "waiting for \(glassTintDescription) to reach \(target)")
            }
            return .changed(change: SettingChange(previous: .display(setting: .glassTint(previous)), current: .display(setting: .glassTint(after.tint))))
        }
    }

    /// Presses the slider's increment or decrement action until its value reaches `target`, stops moving, or the
    /// deadline passes.
    private static func step(_ slider: AXNode, toward target: Double, deadline: Deadline) {
        let stepping = deadline.capped(atMilliseconds: 8000)
        var reading = TintSlider(slider)?.current
        while let value = reading, abs(value - target) > tintTolerance, !stepping.hasPassed {
            reading = stepOnce(slider, from: value, toward: target, deadline: stepping)
        }
    }

    /// One increment or decrement from `value` toward `target`: the value the slider moved to, or nil when it refused,
    /// did not move before the deadline, or went past the target.
    private static func stepOnce(_ slider: AXNode, from value: Double, toward target: Double, deadline: Deadline) -> Double? {
        let rising = value < target
        guard slider.perform(rising ? "AXIncrement" : "AXDecrement") == .success else {
            return nil
        }
        let moved = deadline.poll { TintSlider(slider)?.moved(from: value) }
        guard let moved, rising ? moved <= target + tintTolerance : moved >= target - tintTolerance else {
            return nil
        }
        return moved
    }

    /// The sidebar icon size pop-up button of Appearance: its menu's item chosen, then the button's value read back.
    private static func setSidebarIconSize(_ size: SidebarIconSize, deadline: Deadline, journal: SettingsJournal?) -> DriverResult {
        SystemSettingsUI.withPane(appearancePane, deadline: deadline, readyWhen: { window, within in
            control(in: window, within: within) { $0.identifier == sidebarIconSizeIdentifier } != nil
        }) { window in
            guard let popUp = control(in: window, within: deadline.capped(atMilliseconds: 6000), matching: { $0.identifier == sidebarIconSizeIdentifier }),
                let previous = popUp.textValue.flatMap(SidebarIconSize.init(rawValue:))
            else {
                return .failed(reason: "Appearance has no readable pop-up button \(sidebarIconSizeIdentifier)")
            }
            if let failure = SettingsCommands.record(.display(setting: .sidebarIconSize(previous)), in: journal) {
                return failure
            }
            if previous != size {
                guard popUp.perform("AXPress") == .success else {
                    return .failed(reason: "\(sidebarIconSizeIdentifier) refused the press")
                }
                let menuDeadline = deadline.capped(atMilliseconds: 3000)
                let item = menuDeadline.poll {
                    popUp.descendants(maxDepth: 4, limit: 100, within: menuDeadline).first {
                        $0.role == "AXMenuItem" && TextMatch.equals($0.title ?? "", size.rawValue)
                    }
                }
                guard let item, item.perform("AXPress") == .success else {
                    popUp.descendants(maxDepth: 4, limit: 100, within: deadline).filter { $0.role == "AXMenu" }
                        .forEach { _ = $0.perform("AXCancel") }
                    return .failed(reason: "the sidebar icon size menu has no item \(size.rawValue)")
                }
            }
            let readBack = deadline.capped(atMilliseconds: 4000)
            guard let current = readBack.poll({ popUp.textValue.flatMap(SidebarIconSize.init(rawValue:)).flatMap { $0 == size ? $0 : nil } }) else {
                return .timedOut(stage: "waiting for the sidebar icon size to show \(size.rawValue)")
            }
            return .changed(change: SettingChange(previous: .display(setting: .sidebarIconSize(previous)), current: .display(setting: .sidebarIconSize(current))))
        }
    }

    /// Whether `node` is the Liquid Glass tint slider.
    private static func isTintSlider(_ node: AXNode) -> Bool {
        node.role == "AXSlider" && TextMatch.equals(node.label ?? "", glassTintDescription)
    }

    /// The first control of `window` that `matches`, in one bounded walk.
    private static func control(in window: AXNode, within deadline: Deadline, matching matches: (AXNode) -> Bool) -> AXNode? {
        window.descendants(maxDepth: 24, limit: 8000, within: deadline).first(where: matches)
    }
}

/// The Liquid Glass tint slider's value and range, read once.
private struct TintSlider {
    /// `AXValue`.
    let current: Double
    /// `AXMinValue`.
    let minimum: Double
    /// `AXMaxValue`.
    let maximum: Double

    /// The reading of `slider`, or nothing when one of the three numbers cannot be read or the range is empty.
    init?(_ slider: AXNode) {
        guard let current = slider.number("AXValue"), let minimum = slider.number("AXMinValue"), let maximum = slider.number("AXMaxValue"),
            maximum > minimum
        else {
            return nil
        }
        self.current = current
        self.minimum = minimum
        self.maximum = maximum
    }

    /// Where the slider stands: an end within the tolerance, or the value between.
    var tint: GlassTint {
        if current <= minimum + DisplaySettingsUI.tintTolerance {
            return .clear
        }
        if current >= maximum - DisplaySettingsUI.tintTolerance {
            return .tinted
        }
        return .between(current)
    }

    /// The value now when it has moved away from `earlier`, else nil.
    func moved(from earlier: Double) -> Double? {
        abs(current - earlier) > DisplaySettingsUI.tintTolerance / 10 ? current : nil
    }

    /// The slider value of `tint`.
    func value(of tint: GlassTint) -> Double {
        switch tint {
        case .clear: minimum
        case .tinted: maximum
        case .between(let value): value
        }
    }
}
