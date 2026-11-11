import AppKit
import FabricCore
import Foundation
import Testing

/// Windows the platform suite would have another app open, which nothing of the run can place before they show: System
/// Settings' panes and Control Center, which `FabricTestDriver` drives; the notification banners and alerts, the
/// notification permission prompt and the Notification Center history, which the `NotificationCenter` process draws;
/// the notices `UserNotificationCenter` draws (the dialog census's positive control); the Keychain dialogs `SecurityAgent`
/// draws for a process macOS does not trust with an item (the custody checks look for one, and the shell-launched write
/// may wait on one). Each app shows them where it chooses, the main display; moving one afterwards would still show it
/// there first. So while the run asks for the built-in display and another display is attached, beside it or alone with
/// the lid closed (`FABRIC_WINDOW_SCREEN=builtin`, which the machine queue sets; `WindowScreenRequest.forbidsUnplacedWindows`),
/// whatever would open one is skipped with the reason `skipped(windowOffTheBuiltInDisplay)`: a check through
/// `opensSystemSettingsOrControlCenter`, `showsSystemNotificationUI`, `mayShowAKeychainDialog` or
/// `registersABackgroundItem` (registering the job through `SMAppService` may show macOS's "Background Items Added"
/// notification, and the UI role it needs adds its tile to the Dock). They run when the run does not ask
/// (`scripts/test.sh platform --opt-in` outside the queue, the owner at the Mac), and with the built-in display alone
/// unless they take the person's focus (below). The backstops for a path no check skips fail instead of showing the
/// window: the driver refuses those sessions and the history whenever the run asks (`SystemWindowGate`), and
/// `ScratchBundle.ensureNotificationsAuthorized` refuses to ask for the permission whenever the run asks (the prompt
/// shows where macOS chooses, and answering it presses a button, through its Options menu when that is how it offers
/// Allow). `PlatformSkipTraitTests`
/// (FabricToolingTests) fails when a check that reaches one of these windows lacks its trait.
///
/// The person's focus is ruled out whenever the run asks for the built-in display, with one display or more
/// (`focusIsRuledOut`): no process of the run activates then (`WindowScreenRequest.allowsActivation`; the scratch
/// bundle opens with `open -g`, its roles skip their own activation, `ProbeFocus`), the driver opens neither System
/// Settings nor Control Center nor a menu-bar extra's panel (`SystemWindowGate`), and a check that would take the
/// person's focus is skipped through `takesFocus` with the reason `skipped(takesFocus)`: one whose subject is activation
/// or key state (a Finder-style open, the glass shell), one whose driver opens System Settings or Control Center, one
/// that clicks, replies to or acts on a notification, one that may raise a notice or a Keychain dialog, which come
/// forward as the frontmost window, and AA-P7's Terminal and iTerm2 legs, whose script opens in a new window of the
/// terminal app: it becomes that app's key window and takes the keystrokes when the person is typing in it. Those legs
/// also record themselves `skipped(takesFocus)` in their facts (`HostLeg.runInANewWindow`).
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
    /// displays (`NSScreen.screens`, built-in when `CGDisplayIsBuiltin` holds for the display id) include one that is
    /// not the built-in display.
    @MainActor static var areRuledOut: Bool {
        let displays = NSScreen.screens.map { screen -> Bool in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
        }
        return WindowScreenRequest.forbidsUnplacedWindows(ProcessInfo.processInfo.environment, displays: displays)
    }
}

extension Trait where Self == ConditionTrait {
    /// The trait of a check that takes the person's keyboard focus: its subject is activation or key state (a role
    /// activates itself or hands its activation on, PN-P3's `openFreshInstance`; a Finder-style open, which activates the
    /// scratch bundle; the glass shell measured as the frontmost app, its window made key, put in full screen or back in
    /// front by `fullScreen`, `key` and `restoreFrame`); its test driver opens System Settings, which `NSWorkspace.open`
    /// activates, or Control Center or a menu-bar extra's panel, which take the keyboard while open; it clicks a
    /// notification, which macOS answers by activating the role that receives it (or launching the UI role in front),
    /// replies to one, which moves the keyboard into the banner's reply field, or presses one of its actions through the
    /// Options menu; it may raise a notice of `UserNotificationCenter` or a Keychain dialog of `SecurityAgent`, each a
    /// modal window that comes forward; or it opens a file in a new window of a terminal app (AA-P7's Terminal and iTerm2
    /// legs), which becomes that app's key window. The check is skipped, with `UnplacedWindows.focusSkipReason` as its recorded
    /// reason, whenever the run asks for the built-in display, with one display or more
    /// (`UnplacedWindows.focusIsRuledOut`).
    static var takesFocus: Self {
        .enabled(
            "skipped(takesFocus): the check activates an app, makes a window key, opens System Settings or Control Center, answers a notification or raises a dialog, which takes the person's focus, and the run asks for the built-in display"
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
            "skipped(windowOffTheBuiltInDisplay): the check registers a background item, whose notification macOS may show on the main display beside the UI role's Dock tile, and the run asks for the built-in display while another display is attached"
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
            "skipped(windowOffTheBuiltInDisplay): the check reads or writes login-keychain items, where macOS may show a Keychain dialog on the main display, and the run asks for the built-in display while another display is attached"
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
            "skipped(windowOffTheBuiltInDisplay): the check shows notification banners, alerts, prompts or notices, which macOS draws on the main display, and the run asks for the built-in display while another display is attached"
        ) {
            await MainActor.run { !UnplacedWindows.areRuledOut }
        }
    }

    /// The trait of a check whose test driver opens System Settings or Control Center (a notification, Login Items or
    /// display setting, a Focus): the check is skipped, with `UnplacedWindows.skipReason` as its recorded reason, while
    /// the run rules those windows out (`UnplacedWindows.areRuledOut`).
    static var opensSystemSettingsOrControlCenter: Self {
        .enabled(
            "skipped(windowOffTheBuiltInDisplay): the test driver would open System Settings or Control Center, which show on the main display, and the run asks for the built-in display while another display is attached"
        ) {
            await MainActor.run { !UnplacedWindows.areRuledOut }
        }
    }
}
