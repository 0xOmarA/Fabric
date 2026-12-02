package import AppKit
internal import Foundation

/// The in-app driver's way into a menu a control builds when it is pressed (`press-pick`, `pressed-menu`): an AppKit
/// button whose action makes a menu and pops it up, or SwiftUI's `Menu`, whose menu exists only in the call that shows
/// it, so `MenuCapture` finds nothing to read beforehand.
///
/// `arm` names the item wanted; the driver then presses the control as an assistive client does (`AXPress`). The menu
/// the control built reaches AppKit's pop-up call, which `MenuPopUpIsland` hands to `offer` first: the app's own code
/// brings the menu up to date (`MenuCapture.validate`), the item is found by its titles (each submenu validated in
/// turn) and, when it is enabled, performed with `performActionForItem(at:)`, the call AppKit makes when a person picks
/// it, before the pop-up returns, as during tracking; the pop-up answers that an item was chosen and the menu never
/// shows. A disabled or missing item is not performed and the pop-up answers that nothing was chosen, as when a person
/// dismisses the menu. Only the first menu after the press is taken, and only within `window` of it; every other menu
/// goes to AppKit unchanged.
///
/// What it cannot show: how the menu looks, that it opens where it should, and that an outside assistive client can
/// open it and read its items (a test copy is never frontmost); a row checks that separately where it may bring its
/// copy forward.
@MainActor
package enum MenuBuiltAtPress {
    /// What the last press led to.
    package enum Outcome: Equatable, Sendable {
        /// Armed; no menu yet.
        case waiting(control: String)
        /// The item was performed; `items` are the titles of the menu it was in, as the app had validated them.
        case picked(control: String, item: String, items: [String], checked: [String] = [])
        /// The menu came but the item was missing or disabled; `reason` says which.
        case refused(control: String, reason: String)
        /// No menu came within the window.
        case noMenu(control: String)
        /// A menu began tracking while armed without passing a pop-up call the island replaces.
        case escaped(control: String, menu: String)
    }

    /// How long after the press a menu is taken.
    package static let window: Duration = .seconds(5)

    /// The wanted item, the control's name and the arming's number, while armed.
    private static var wanted: (titles: [String], control: String, number: Int)?
    static var captureItemDrawing: ((NSMenu) -> Void)?

    /// The armings so far, so an expiry acts only on its own.
    private static var armings = 0
    /// What the last press led to; nil before the first.
    package private(set) static var last: Outcome?
    /// The observer of menus that begin tracking while armed.
    private static var tracking: (any NSObjectProtocol)?

    /// Waits for the next menu a press builds, to perform the item `titles` names (a submenu's titles in turn) in it;
    /// `control` names the pressed control in the outcome. Installs the pop-up replacements on first use.
    package static func arm(titles: [String], control: String) {
        prepare()
        armings += 1
        let number = armings
        wanted = (titles, control, number)
        last = .waiting(control: control)
        let seconds = Double(window.components.seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated {
                guard let current = wanted, current.number == number else { return }
                wanted = nil
                last = .noMenu(control: current.control)
            }
        }
    }

    /// Puts the pop-up replacements in place and watches for a menu that tracks past them: the first `press-pick`
    /// request does this as it arrives, before it looks for its control, and nothing else in the app does.
    package static func prepare() {
        MenuPopUpIsland.install { offer($0) }
        watchTracking()
    }

    /// Takes `menu` when armed: performs the wanted item and answers whether it did; nil when not armed, so AppKit shows
    /// the menu as always.
    package static func offer(_ menu: NSMenu) -> Bool? {
        guard let current = wanted else { return nil }
        wanted = nil
        MenuCapture.validate(menu)
        captureItemDrawing?(menu)
        captureItemDrawing = nil
        var owner = menu
        for (index, title) in current.titles.enumerated() {
            let shown = owner.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
            guard let item = owner.items.first(where: { $0.title == title && !$0.isHidden }) else {
                last = .refused(control: current.control, reason: "no menu item \(title); found \(shown)")
                return false
            }
            guard item.isEnabled else {
                last = .refused(control: current.control, reason: "the menu item \(title) is disabled")
                return false
            }
            if index == current.titles.count - 1 {
                let checked = owner.items.filter { !$0.isHidden && $0.state == .on }.map(\.title)
                last = .picked(control: current.control, item: current.titles.joined(separator: "/"), items: shown, checked: checked)
                owner.performActionForItem(at: owner.index(of: item))
                return true
            }
            guard let sub = item.submenu else {
                last = .refused(control: current.control, reason: "the menu item \(title) has no submenu")
                return false
            }
            MenuCapture.validate(sub)
            owner = sub
        }
        last = .refused(control: current.control, reason: "no item named")
        return false
    }

    /// Notes a menu that begins tracking while armed, one that reached AppKit past the replaced pop-up calls, so the
    /// driver says so instead of waiting out the window.
    private static func watchTracking() {
        guard tracking == nil else { return }
        tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            let title = (note.object as? NSMenu)?.title ?? ""
            MainActor.assumeIsolated {
                guard let current = wanted else { return }
                wanted = nil
                last = .escaped(control: current.control, menu: title)
            }
        }
    }

    /// Forgets the arming and the outcome (tests).
    package static func reset() {
        wanted = nil
        last = nil
    }
}
