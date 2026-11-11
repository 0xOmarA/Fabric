internal import FabricCore
internal import Foundation
internal import os
package import ScreenCaptureKit

/// The system's screen and window picker as Fabric drives it: `SCContentSharingPicker.shared` in the shipping app
/// (`SystemContentSharingPicker`, behind `SystemDeviceGate`), a silent picker in every test engine
/// (`SilentContentSharingPicker`) and recording doubles in the tests, which never show the real picker.
@MainActor
package protocol ContentSharingPicking: AnyObject {
    /// Whether the picker is active, which its menu bar item needs while a share runs.
    var isActive: Bool { get set }
    /// Adds `observer`, which hears the user's choices, cancels and failures.
    func add(_ observer: any SCContentSharingPickerObserver)
    /// Shows the picker.
    func present()
}

/// The system's picker behind the process's device gate (`SystemDeviceGate`, ES 1.6.6, E5): only the shipping app shows
/// `SCContentSharingPicker.shared`. Built in a test process, a suite bundle or an unbundled `swift run Fabric` (an engine
/// configured for the Mac's devices builds it), it never touches the system's picker: a present is refused, counted and
/// logged, and its observers hear that the picker could not start, so the waiting pick answers `unavailable` instead of
/// a window opening on the Mac.
@MainActor
package final class SystemContentSharingPicker: ContentSharingPicking {
    /// Whether this process may show the system's picker, read once from the process's main bundle.
    package let devices: SystemDeviceGate
    /// The presents refused because this process is not the shipping app.
    package private(set) var refusedPresents = 0
    /// The system's picker, reached only when the gate allows it.
    private let system: any ContentSharingPicking
    /// The observers of a refused picker, told of each refusal.
    private var observers: [any SCContentSharingPickerObserver] = []
    /// The activity a refused picker reports, never the system's.
    private var refusedActivity = false

    /// The process's one picker, if this process is the shipping app.
    package convenience init() {
        self.init(system: SharedContentSharingPicker())
    }

    /// A picker over `system` once the gate allows it; a test hands a recording picker to watch the gate.
    init(system: any ContentSharingPicking) {
        devices = SystemDeviceGate.standing(of: .main)
        self.system = system
    }

    /// Whether the system's picker is active; a refused picker keeps its own value and never reads the system's.
    package var isActive: Bool {
        get { devices == .allowed ? system.isActive : refusedActivity }
        set {
            guard devices == .allowed else {
                refusedActivity = newValue
                return
            }
            system.isActive = newValue
        }
    }

    /// Adds `observer` to the system's picker, or keeps it to tell it of refusals.
    package func add(_ observer: any SCContentSharingPickerObserver) {
        guard devices == .allowed else {
            observers.append(observer)
            return
        }
        system.add(observer)
    }

    /// Shows the system's picker in the shipping app; anywhere else counts the refusal and tells the observers that the
    /// picker could not start.
    package func present() {
        guard devices == .allowed else {
            refusedPresents += 1
            Log.voip.fault("the system's screen picker was refused: \(SystemDeviceGate.refusal, privacy: .public)")
            for observer in observers {
                observer.contentSharingPickerStartDidFailWithError(PickerRefusal())
            }
            return
        }
        system.present()
    }
}

/// `SCContentSharingPicker.shared` itself, reached only through `SystemContentSharingPicker`'s gate.
@MainActor
final class SharedContentSharingPicker: ContentSharingPicking {
    /// The process's one picker.
    init() {}

    /// Whether the system's picker is active.
    var isActive: Bool {
        get { SCContentSharingPicker.shared.isActive }
        set { SCContentSharingPicker.shared.isActive = newValue }
    }

    /// Adds `observer` to the system's picker.
    func add(_ observer: any SCContentSharingPickerObserver) {
        SCContentSharingPicker.shared.add(observer)
    }

    /// Shows the system's picker.
    func present() {
        SCContentSharingPicker.shared.present()
    }
}

/// The picker of every test engine (`.automated`, `.suiteBundle`): it shows nothing and touches nothing of the system;
/// each present is counted and answered as a picker that could not start, so a pick on a test engine
/// (`SystemScreenPicker(engine:).pick()`) returns `unavailable` at once. A test that is about picking scripts its own
/// picker.
@MainActor
package final class SilentContentSharingPicker: ContentSharingPicking {
    /// Whether a running share or a waiting pick would keep the picker active.
    package var isActive = false
    /// The presents asked for, none of them shown.
    package private(set) var presents = 0
    /// The observers, told that the picker could not start.
    private var observers: [any SCContentSharingPickerObserver] = []

    /// A picker that has shown nothing.
    package init() {}

    /// Keeps `observer`.
    package func add(_ observer: any SCContentSharingPickerObserver) {
        observers.append(observer)
    }

    /// Counts the present and tells the observers the picker could not start.
    package func present() {
        presents += 1
        for observer in observers {
            observer.contentSharingPickerStartDidFailWithError(PickerRefusal())
        }
    }
}

/// Why a gated or silent picker did not start: the system's picker is shown only in the shipping app.
nonisolated struct PickerRefusal: Error, CustomStringConvertible {
    /// The gate's refusal.
    var description: String {
        SystemDeviceGate.refusal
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
/// let activity = ScreenSharingActivity(picker: SystemContentSharingPicker())   // the shipping app's engine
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

    /// The activity of `picker`; no default, so no composition reaches the system's picker by omission.
    package init(picker: any ContentSharingPicking) {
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
