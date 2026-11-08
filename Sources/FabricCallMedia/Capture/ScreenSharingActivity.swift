internal import CoreGraphics
package import ScreenCaptureKit

/// The system's screen and window picker as Fabric drives it: `SCContentSharingPicker.shared` in the app, a recording
/// double in the tests, which never show the real picker.
@MainActor
package protocol ContentSharingPicking: AnyObject {
    /// Whether the picker is active, which its menu bar item needs while a share runs.
    var isActive: Bool { get set }
    /// Adds `observer`, which hears the user's choices, cancels and failures.
    func add(_ observer: any SCContentSharingPickerObserver)
    /// Shows the picker.
    func present()
}

/// `SCContentSharingPicker.shared`, the picker of the running app.
@MainActor
package final class SystemContentSharingPicker: ContentSharingPicking {
    /// The process's one picker.
    package init() {}

    /// Whether the system's picker is active.
    package var isActive: Bool {
        get { SCContentSharingPicker.shared.isActive }
        set { SCContentSharingPicker.shared.isActive = newValue }
    }

    /// Adds `observer` to the system's picker.
    package func add(_ observer: any SCContentSharingPickerObserver) {
        SCContentSharingPicker.shared.add(observer)
    }

    /// Shows the system's picker.
    package func present() {
        SCContentSharingPicker.shared.present()
    }
}

/// A running screen capture the picker's menu bar item can point at other content (DESIGN.md 3.25.6).
@MainActor
protocol RetargetableCapture: AnyObject {
    /// Captures `filter` from now on, at its own size.
    func retarget(_ filter: SCContentFilter)
}

/// Whether the system's picker is active, from one place (DESIGN.md 3.25.6, ES 1.6.6): it is active exactly while a pick
/// waits for the user or a share runs. A pick that ends in any way (chosen, closed, failed) leaves it as the running
/// shares need it, so a cancelled pick for other content never stops the menu bar item of a running share, and a pick
/// whose share then fails to start or to be placed leaves it inactive. Content the user changes from the menu bar item
/// reaches the running capture of that stream, never the engine's list of picked content.
///
/// ```swift
/// let activity = ScreenSharingActivity(picker: SystemContentSharingPicker())
/// activity.pickBegan()
/// ```
@MainActor
package final class ScreenSharingActivity {
    /// The picker whose activity this keeps.
    package let picker: any ContentSharingPicking
    /// Whether a pick waits for the user.
    package private(set) var picking = false
    /// The running captures, by the identity of their stream.
    private var running: [ObjectIdentifier: any RetargetableCapture] = [:]

    /// The activity of `picker`.
    package init(picker: any ContentSharingPicking = SystemContentSharingPicker()) {
        self.picker = picker
    }

    /// The number of shares running.
    package var runningShares: Int {
        running.count
    }

    /// A pick starts waiting for the user: the picker becomes active.
    package func pickBegan() {
        picking = true
        apply()
    }

    /// The pick ended, chosen, closed or failed: the picker stays active only for the running shares.
    package func pickEnded() {
        picking = false
        apply()
    }

    /// The capture of `stream` started.
    func began(_ capture: any RetargetableCapture, stream: ObjectIdentifier) {
        running[stream] = capture
        apply()
    }

    /// The capture of `stream` stopped, by Fabric or on its own.
    func ended(stream: ObjectIdentifier) {
        running[stream] = nil
        apply()
    }

    /// The user chose other content for `stream` from the picker's menu bar item: that capture follows it. Whether it
    /// changed is reported back, so an update for a stream no capture runs is dropped.
    @discardableResult
    package func retarget(_ stream: ObjectIdentifier, to filter: SCContentFilter) -> Bool {
        guard let capture = running[stream] else {
            return false
        }
        capture.retarget(filter)
        return true
    }

    /// The picker's activity from the facts.
    private func apply() {
        let active = picking || !running.isEmpty
        if picker.isActive != active {
            picker.isActive = active
        }
    }
}
