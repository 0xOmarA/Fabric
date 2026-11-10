import AppKit
import FabricCore
import Foundation
import Testing

/// Windows the platform suite would have another app open, which nothing of the run can place before they show: System
/// Settings' panes and Control Center, which `FabricTestDriver` drives; the notification banners and alerts, the
/// notification permission prompt and the Notification Center history, which the `NotificationCenter` process draws;
/// the notices `UserNotificationCenter` draws (the dialog census's positive control); the Keychain dialogs `SecurityAgent`
/// draws for a process macOS does not trust with an item (the custody checks look for one, and the shell-launched write
/// may wait on one); and the windows Terminal and
/// iTerm2 open for AA-P7's legs. Each app shows them where it chooses, the main display; moving one afterwards would
/// still show it there first. So while the run asks for the built-in display beside another one
/// (`FABRIC_WINDOW_SCREEN=builtin`, which the machine queue sets; `WindowScreenRequest.forbidsUnplacedWindows`),
/// whatever would open one is skipped with the reason `skipped(windowOffTheBuiltInDisplay)`: a check through
/// `opensSystemSettingsOrControlCenter`, `showsSystemNotificationUI`, `mayShowAKeychainDialog` or
/// `registersABackgroundItem` (registering the job through `SMAppService` may show macOS's "Background Items Added"
/// notification, and the UI role it needs adds its tile to the Dock), a leg of AA-P7 in its facts. They run when the
/// run does not ask (`scripts/test.sh platform --opt-in` outside the queue, the owner at the Mac) or with the built-in
/// display alone. The backstops for a path no check skips fail instead of showing the window: the driver refuses those
/// sessions and the history (`SystemWindowGate`), and `ScratchBundle.ensureNotificationsAuthorized` refuses to ask
/// for the permission. `PlatformSkipTraitTests` (FabricToolingTests) fails when a check that reaches one of these
/// windows lacks its trait.
///
/// The person's focus is ruled out whenever the run asks for the built-in display, with one display or more
/// (`focusIsRuledOut`): no process of the run activates then (`WindowScreenRequest.allowsActivation`; the scratch
/// bundle opens with `open -g`, its roles skip their own activation, `ProbeFocus`), and a check whose subject is
/// activation or key state, a Finder-style open or the glass shell, is skipped through `takesFocus` with the reason
/// `skipped(takesFocus)`.
enum UnplacedWindows {
    /// The reason a check or leg skipped for this records.
    static let skipReason = "skipped(windowOffTheBuiltInDisplay)"

    /// The reason a check that would take the person's focus records.
    static let focusSkipReason = "skipped(takesFocus)"

    /// Whether the run rules out taking the person's focus now: its environment asks for the built-in display
    /// (`WindowScreenRequest.allowsActivation`), whatever displays are attached.
    static var focusIsRuledOut: Bool {
        !WindowScreenRequest.allowsActivation(ProcessInfo.processInfo.environment)
    }

    /// Whether the run rules these windows out now: its environment asks for the built-in display, and the attached
    /// displays (`NSScreen.screens`, built-in when `CGDisplayIsBuiltin` holds for the display id) have it beside another.
    @MainActor static var areRuledOut: Bool {
        let displays = NSScreen.screens.map { screen -> Bool in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
        }
        return WindowScreenRequest.forbidsUnplacedWindows(ProcessInfo.processInfo.environment, displays: displays)
    }
}

extension Trait where Self == ConditionTrait {
    /// The trait of a check whose subject is activation or key state: it has a role activate itself or hand its
    /// activation on (PN-P3's `openFreshInstance`), opens the scratch bundle as Finder does (an open that activates it),
    /// or measures the glass shell as the frontmost app, making its window key, putting it in full screen or back in
    /// front (`fullScreen`, `key`, `restoreFrame`). Each
    /// takes the person's keyboard focus and puts the scratch bundle's menus in the menu bar, so the check is skipped,
    /// with `UnplacedWindows.focusSkipReason` as its recorded reason, whenever the run asks for the built-in display
    /// (`UnplacedWindows.focusIsRuledOut`).
    static var takesFocus: Self {
        .enabled(
            "skipped(takesFocus): the check activates the scratch bundle or makes its window key, which takes the person's focus, and the run asks for the built-in display"
        ) {
            !UnplacedWindows.focusIsRuledOut
        }
    }

    /// The trait of a check that registers the scratch bundle's job through `SMAppService` (every check that starts
    /// both roles): macOS may show its "Background Items Added" notification on the main display, and the UI role that
    /// registers it is a regular app with a tile in the Dock. The check is skipped, with `UnplacedWindows.skipReason` as
    /// its recorded reason, while the run rules those out (`UnplacedWindows.areRuledOut`).
    static var registersABackgroundItem: Self {
        .enabled(
            "skipped(windowOffTheBuiltInDisplay): the check registers a background item, whose notification macOS may show on the main display beside the UI role's Dock tile, and the run asks for the built-in display beside another one"
        ) {
            await MainActor.run { !UnplacedWindows.areRuledOut }
        }
    }

    /// The trait of a check that reads or writes the scratch bundle's items in the login keychain from a role, a one-shot
    /// probe or a shell-launched process, where macOS shows a Keychain dialog to a process it does not trust with an
    /// item. The check is skipped, with `UnplacedWindows.skipReason` as its recorded reason, while the run rules those
    /// windows out (`UnplacedWindows.areRuledOut`).
    static var mayShowAKeychainDialog: Self {
        .enabled(
            "skipped(windowOffTheBuiltInDisplay): the check reads or writes login-keychain items, where macOS may show a Keychain dialog on the main display, and the run asks for the built-in display beside another one"
        ) {
            await MainActor.run { !UnplacedWindows.areRuledOut }
        }
    }

    /// The trait of a check that shows what the `NotificationCenter` or `UserNotificationCenter` process draws: it posts
    /// a notification (a banner or an alert shows), presses or replies to one, asks for the notification permission or
    /// answers its prompt, or shows a notice through `UserNotificationCenter`. The check is skipped, with
    /// `UnplacedWindows.skipReason` as its recorded reason, while the run rules those windows out
    /// (`UnplacedWindows.areRuledOut`).
    static var showsSystemNotificationUI: Self {
        .enabled(
            "skipped(windowOffTheBuiltInDisplay): the check shows notification banners, alerts, prompts or notices, which macOS draws on the main display, and the run asks for the built-in display beside another one"
        ) {
            await MainActor.run { !UnplacedWindows.areRuledOut }
        }
    }

    /// The trait of a check whose test driver opens System Settings or Control Center (a notification, Login Items or
    /// display setting, a Focus): the check is skipped, with `UnplacedWindows.skipReason` as its recorded reason, while
    /// the run rules those windows out (`UnplacedWindows.areRuledOut`).
    static var opensSystemSettingsOrControlCenter: Self {
        .enabled(
            "skipped(windowOffTheBuiltInDisplay): the test driver would open System Settings or Control Center, which show on the main display, and the run asks for the built-in display beside another one"
        ) {
            await MainActor.run { !UnplacedWindows.areRuledOut }
        }
    }
}
