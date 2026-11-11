// The wire types of the driver's JSON-lines channel (PN 4.2; ES 1.13.7).
//
// Every line of `requests.jsonl` is one `DriverRequest`, every line of `responses.jsonl` one `DriverResponse`. The
// suite in `Tests/Platform` keeps a field-for-field copy of these types (`Support/DriverProtocol.swift`), because a
// test target cannot import an executable; both sides rely on Swift's synthesised `Codable`, so the copies stay
// compatible exactly as long as their declarations are identical, which `DriverProtocolCopyTests` (FabricToolingTests)
// checks by comparing both files below their header comments.

/// One command from the suite, with the time the driver may spend on it.
struct DriverRequest: Codable, Equatable {
    /// Echoed by the response so the suite matches answers to questions.
    let id: String
    /// How long the driver may work on the command before it answers `timedOut`.
    let timeoutMilliseconds: Int
    /// What to do.
    let command: DriverCommand
}

/// The answer to one request; the driver also writes one unsolicited response with id `hello` at start.
struct DriverResponse: Codable, Equatable {
    /// The id of the request answered, or `hello` for the start-up status.
    let id: String
    /// The outcome.
    let result: DriverResult
}

/// What the suite asks the driver to do. Commands that read or press another application's interface need the
/// Accessibility grant and answer `accessibilityNotGranted` without it; `capture` needs the Screen Recording grant and
/// answers `screenRecordingNotGranted` without it; every interface step and `capture` answer `screenLocked` while the
/// screen is locked; `status`, `presence`, `watchPresence`, `openApplication`, `systemDialogs`, `restoreAll` (with
/// nothing journaled) and `quit` need neither grant.
enum DriverCommand: Codable, Equatable {
    /// Report the driver's pid, its Accessibility and Screen Recording grants and whether the screen is locked.
    case status
    /// Capture one window by its window number into a PNG at `path` (ScreenCaptureKit, DESIGN.md 2.9.11).
    case capture(windowNumber: Int, path: String)
    /// Find a notification by its text, on a banner or (if the scope allows) in Notification Center.
    case findNotification(match: NotificationMatch, scope: NotificationScope)
    /// Click a notification (its default action), then optionally watch an application's presence.
    case clickNotification(match: NotificationMatch, scope: NotificationScope, watch: PresenceWatch?)
    /// Press one named action of a notification ("Mark as Read", an item of its Options menu).
    case pressNotificationAction(
        match: NotificationMatch, scope: NotificationScope, action: String, watch: PresenceWatch?)
    /// Press the notification's Reply action, type `text` and send it.
    case replyToNotification(match: NotificationMatch, scope: NotificationScope, text: String, watch: PresenceWatch?)
    /// Wait until no banner matches any more (the banner timed out or was dismissed).
    case awaitBannerGone(match: NotificationMatch)
    /// Wait for the notification permission prompt of the named application and answer it.
    case answerPermissionPrompt(appName: String, answer: PermissionAnswer)
    /// Read the "Allow in the Background" row of the first of `names` found in Login Items & Extensions.
    case readLoginItem(names: [String])
    /// Switch that row on or off (journaled).
    case setLoginItem(names: [String], state: SwitchState)
    /// Change one notification setting of an application in System Settings > Notifications (journaled).
    case setNotificationSetting(app: AppReference, setting: NotificationSetting)
    /// Remove the application's entry from System Settings > Notifications if its page offers a removal button,
    /// confirmed and verified; not journaled, so the suite sends it only for a scratch identifier it means to forget.
    case removeNotificationSettings(app: AppReference)
    /// Switch Do Not Disturb on or off through Control Center (journaled before the press); refused while a Focus other
    /// than Do Not Disturb is active.
    case setFocus(state: FocusState)
    /// Report which Focus Control Center's Focus list shows, changing nothing.
    case readFocus
    /// Change one display setting the glass checks switch (Reduce Transparency, Increase Contrast, the Liquid Glass
    /// tint, the sidebar icon size) in System Settings, journaled (DESIGN.md 2.9.11 and 4.2, CR-W14-56).
    case setDisplaySetting(setting: DisplaySetting)
    /// Report the Dock tiles, menu-bar ownership, status items and app-switcher entries of a bundle now.
    case presence(target: PresenceTarget)
    /// Sample the presence every 25 ms for a while and report the maxima.
    case watchPresence(watch: PresenceWatch)
    /// Open an application bundle through LaunchServices.
    case openApplication(path: String, mode: OpenMode)
    /// Report on-screen windows of the processes that show Keychain and authentication dialogs.
    case systemDialogs
    /// Dump the Accessibility tree of an application as text, after opening the surface `target` names, for finding
    /// the controls of an interface macOS changed.
    case dumpTree(target: TreeDumpTarget)
    /// Deliver a mouse gesture at screen points (the global display space, origin at the top left of the main display) to
    /// the scratch bundle's process whose window is there, and to no other process: a drag or a double click.
    case pointer(gesture: PointerGesture)
    /// Restore every journaled setting, newest first; entries whose target no longer exists are dropped, entries that
    /// cannot be restored stay journaled and are reported.
    case restoreAll
    /// Answer and terminate.
    case quit
}

/// Text that identifies one notification.
struct NotificationMatch: Codable, Equatable {
    /// The posting application's display name, as Notification Center shows it.
    let appName: String
    /// Text the notification's title or body contains (the probe puts the notification identifier in its body).
    let text: String
}

/// Where a notification may be looked for.
enum NotificationScope: String, Codable, Equatable {
    /// Only on-screen banners and alerts.
    case banner
    /// Banners first, then the Notification Center history, which the driver opens through the clock and closes.
    case bannerOrNotificationCenter
}

/// An application whose presence is reported.
struct PresenceTarget: Codable, Equatable {
    /// Its bundle identifier.
    let bundleIdentifier: String
    /// Its bundle folder, which tells this copy's processes and Dock tiles from other copies'.
    let bundlePath: String
}

/// A mouse gesture `pointer` posts.
struct PointerGesture: Codable, Equatable {
    /// What the gesture is.
    let kind: PointerKind
    /// Where it starts, in screen points from the main display's left edge.
    let x: Double
    /// Where it starts, in screen points from the main display's top edge.
    let y: Double
    /// How far a drag moves the pointer along x; nothing for a double click.
    let dx: Double
    /// How far a drag moves the pointer along y (down is positive); nothing for a double click.
    let dy: Double
}

/// The gestures `pointer` posts.
enum PointerKind: String, Codable, Equatable {
    /// The left button pressed at the start, moved by `dx` and `dy` in steps, released there.
    case drag
    /// Two left clicks at the start, the second counted as a double click.
    case doubleClick
}

/// Presence sampling after an action.
struct PresenceWatch: Codable, Equatable {
    /// The application watched.
    let target: PresenceTarget
    /// How long to sample.
    let milliseconds: Int
}

/// The two buttons of the notification permission prompt.
enum PermissionAnswer: String, Codable, Equatable {
    /// "Allow".
    case allow
    /// "Don't Allow".
    case dontAllow
}

/// The state of a switch or checkbox.
enum SwitchState: String, Codable, Equatable {
    /// Switched on, checked.
    case on
    /// Switched off, unchecked.
    case off
}

/// An application as System Settings > Notifications lists it.
struct AppReference: Codable, Equatable {
    /// The display name in the list.
    let name: String
    /// The bundle identifier, which deep-links to the application's page.
    let bundleIdentifier: String
}

/// One notification setting of an application, with the value to set (or the value it had).
enum NotificationSetting: Codable, Equatable {
    /// "Allow notifications".
    case allowNotifications(SwitchState)
    /// "Show in Notification Center".
    case showInNotificationCenter(SwitchState)
    /// "Play sound for notifications".
    case playSound(SwitchState)
    /// The alert style ("None", "Banners", "Alerts"); `none` with sound off is how "Deliver Quietly" is set.
    case alertStyle(AlertStyle)
}

/// The notification alert styles of System Settings.
enum AlertStyle: String, Codable, Equatable {
    /// "None": delivered to Notification Center only.
    case none
    /// "Banners": shown and dismissed automatically.
    case banners
    /// "Alerts": shown until dismissed.
    case alerts
}

/// The application tree `dumpTree` reads and what opens the surface first.
struct TreeDumpTarget: Codable, Equatable {
    /// Where the dump starts.
    let root: DumpRoot
    /// What the driver does before the dump; it is undone afterwards.
    let preparation: DumpPreparation
    /// The deepest level dumped below each window.
    let maxDepth: Int
}

/// Where `dumpTree` starts.
enum DumpRoot: Codable, Equatable {
    /// The application element of the first running process of this bundle, its extras menu bar and its windows.
    case application(bundleIdentifier: String)
    /// The element drawn at this point of the screen (top-left origin, in points), preceded by its ancestors.
    case elementAt(x: Double, y: Double)
}

/// What the driver does before `dumpTree` reads a tree.
enum DumpPreparation: Codable, Equatable {
    /// Nothing: the tree as it is.
    case nothing
    /// Open this `x-apple.systempreferences:` URL (System Settings is quit afterwards).
    case openURL(String)
    /// Press the menu-bar extra with this identifier (`com.apple.menuextra.clock`), pressed again afterwards.
    case pressMenuExtra(identifier: String)
}

/// How `openApplication` asks LaunchServices.
enum OpenMode: String, Codable, Equatable {
    /// As Finder and the Dock do: an already running instance of the bundle may receive the open instead.
    case likeFinder
    /// Always a new instance (`open -n`).
    case newInstance
}

/// The outcome of one command.
enum DriverResult: Codable, Equatable {
    /// The driver is not trusted for Accessibility; `instruction` names the one-time step for the owner.
    case accessibilityNotGranted(instruction: String)
    /// What was looked for did not appear before the deadline. A settings command answers it only when the pane loaded
    /// and the background item or the application's Notifications page is not in it, which is how `restoreAll` tells a
    /// target that no longer exists from a failure.
    case notFound(what: String)
    /// The command did not finish before its deadline; `stage` names the step it was in.
    case timedOut(stage: String)
    /// The command could not be performed.
    case failed(reason: String)
    /// `status`.
    case status(report: DriverStatus)
    /// `findNotification`.
    case notification(sighting: NotificationSighting)
    /// `clickNotification`, `pressNotificationAction`, `replyToNotification`.
    case acted(outcome: ActionOutcome)
    /// `awaitBannerGone`: no banner matches any more.
    case bannerGone
    /// `answerPermissionPrompt`.
    case promptAnswered(outcome: PromptOutcome)
    /// `readLoginItem`, `setLoginItem` (the state after the change).
    case loginItem(observation: LoginItemObservation)
    /// `setNotificationSetting`, `setFocus`.
    case changed(change: SettingChange)
    /// `readFocus`.
    case focus(observation: FocusObservation)
    /// `removeNotificationSettings`.
    case removal(outcome: RemovalOutcome)
    /// `presence`.
    case presence(report: PresenceReport)
    /// `watchPresence`.
    case presenceSummary(summary: PresenceSummary)
    /// `openApplication`: the pid LaunchServices reported.
    case opened(pid: Int32)
    /// `systemDialogs`.
    case dialogs(windows: [DialogWindow])
    /// `dumpTree`: one line per element, indented by depth.
    case tree(lines: [String])
    /// `restoreAll`: what happened to each journal entry.
    case restored(report: RestoreReport)
    /// `quit`.
    case quitting
    /// `pointer`: the gesture's events were posted.
    case pointed
    /// `capture`: the image written.
    case captured(capture: WindowCaptureReport)
    /// The driver may not record the screen; `instruction` names the one-time step for the owner.
    case screenRecordingNotGranted(instruction: String)
    /// The screen is locked, so no interface step or capture can run; `instruction` says what to do.
    case screenLocked(instruction: String)
}

/// A capture the driver wrote.
struct WindowCaptureReport: Codable, Equatable {
    /// The PNG's path.
    let path: String
    /// Its width in pixels.
    let pixelWidth: Int
    /// Its height in pixels.
    let pixelHeight: Int
    /// The display's points-to-pixels scale.
    let scale: Double
    /// The window's width in points.
    let frameWidth: Double
    /// The window's height in points.
    let frameHeight: Double
}

/// The driver process, its two grants and the screen's state, read once at start (`hello`) and on every `status`, so a
/// run confirms both grants before its first step and the owner is never asked twice (DESIGN.md 4.4).
struct DriverStatus: Codable, Equatable {
    /// The driver's pid, so the suite notices when it exits.
    let pid: Int32
    /// Whether `AXIsProcessTrustedWithOptions` trusts the driver.
    let accessibility: AccessibilityTrust
    /// The one-time step that grants the trust, also when it is already granted.
    let instruction: String
    /// Whether `CGPreflightScreenCaptureAccess` lets the driver capture the screen.
    let screenRecording: ScreenRecordingTrust
    /// The one-time step that grants Screen Recording, also when it is already granted.
    let screenRecordingInstruction: String
    /// Whether the screen is locked now.
    let screen: ScreenState
    /// The driver's bundle folder.
    let bundlePath: String
    /// The machine-wide settings journal file, so the runner can check it is the one its lock covers and name it.
    let journalPath: String
    /// The settings journal now: what the driver changed and has not restored yet.
    let journal: JournalContents
}

/// What the settings journal holds.
enum JournalContents: Codable, Equatable {
    /// The journaled settings, oldest first, each with the value to restore; empty when nothing is changed.
    case entries(settings: [SettingValue])
    /// The journal exists but cannot be read or holds a line that does not decode; the reason is kept.
    case unreadable(reason: String)
}

/// Whether the driver may use the Accessibility API.
enum AccessibilityTrust: String, Codable, Equatable {
    /// Trusted.
    case granted
    /// Not trusted.
    case notGranted
}

/// Whether the driver may capture the screen with ScreenCaptureKit.
enum ScreenRecordingTrust: String, Codable, Equatable {
    /// Granted.
    case granted
    /// Not granted.
    case notGranted
}

/// Whether the login session's screen is locked.
enum ScreenState: String, Codable, Equatable {
    /// Unlocked: windows, banners and System Settings show.
    case unlocked
    /// Locked: nothing on screen can be read or captured.
    case locked
}

/// Where a notification was found.
enum NotificationPlace: String, Codable, Equatable {
    /// An on-screen banner or alert.
    case banner
    /// The Notification Center history.
    case notificationCenter
}

/// A notification the driver found.
struct NotificationSighting: Codable, Equatable {
    /// Where it was.
    let place: NotificationPlace
    /// The texts of its element and descendants.
    let texts: [String]
    /// Its action names as Accessibility lists them.
    let actions: [String]
}

/// What an action on a notification did.
struct ActionOutcome: Codable, Equatable {
    /// Where the notification was.
    let place: NotificationPlace
    /// The Accessibility action or button that was pressed last.
    let pressed: String
    /// The frontmost application right after the action and any watch.
    let frontmost: RunningIdentity?
    /// The presence observed after the action, when a watch was asked for.
    let presence: PresenceSummary?
}

/// A running application.
struct RunningIdentity: Codable, Equatable {
    /// Its pid.
    let pid: Int32
    /// Its bundle identifier, absent for a process without one.
    let bundleIdentifier: String?
}

/// An answered permission prompt.
struct PromptOutcome: Codable, Equatable {
    /// The answer given.
    let answer: PermissionAnswer
    /// The prompt's texts.
    let texts: [String]
}

/// A row of "Allow in the Background".
struct LoginItemObservation: Codable, Equatable {
    /// The name of `names` that matched.
    let matchedName: String
    /// Every text of the row (name, subtitle).
    let texts: [String]
    /// The row's icon.
    let icon: IconObservation
    /// The switch's state.
    let state: SwitchState
}

/// Whether a row shows an icon.
enum IconObservation: Codable, Equatable {
    /// An image element, with its accessibility description (often empty).
    case image(description: String)
    /// No image element in the row.
    case absent
}

/// A journaled change of a setting.
struct SettingChange: Codable, Equatable {
    /// What was changed, with the value it had before.
    let previous: SettingValue
    /// The value it has now.
    let current: SettingValue
}

/// A setting with its value.
enum SettingValue: Codable, Equatable {
    /// A Login Items row.
    case loginItem(name: String, state: SwitchState)
    /// A notification setting of an application.
    case notification(app: AppReference, setting: NotificationSetting)
    /// The Focus that Control Center shows.
    case focus(state: FocusState)
    /// A display setting of Accessibility > Display or Appearance.
    case display(setting: DisplaySetting)
}

/// A display setting with its value, as System Settings shows it on macOS 27: Accessibility > Display's "Increase
/// contrast" (`AX_INCREASE_CONTRAST`) and "Reduce transparency" (`AX_REDUCE_TRANSPARENCY`) switches, Appearance's
/// "Liquid Glass Tint Amount" slider and its "Sidebar icon size" pop-up button (`SidebarIconSizePicker`).
enum DisplaySetting: Codable, Equatable {
    /// "Increase contrast".
    case increaseContrast(SwitchState)
    /// "Reduce transparency".
    case reduceTransparency(SwitchState)
    /// The Liquid Glass tint slider: the glass setting of DESIGN.md 2.9.11, whose two ends the glass checks measure.
    case glassTint(GlassTint)
    /// "Sidebar icon size", which `NSTableView.RowSizeStyle.default` follows (DESIGN.md 4.2 R15).
    case sidebarIconSize(SidebarIconSize)
}

/// Where the Liquid Glass tint slider stands.
enum GlassTint: Codable, Equatable {
    /// At its minimum: the clear end.
    case clear
    /// At its maximum: the tinted end.
    case tinted
    /// Between the ends, at this value of the slider's own scale; only ever a journaled previous value.
    case between(Double)
}

/// The sidebar icon sizes of Appearance, as its pop-up menu names them.
enum SidebarIconSize: String, Codable, Equatable, CaseIterable {
    /// "Small".
    case small = "Small"
    /// "Medium", the default.
    case medium = "Medium"
    /// "Large".
    case large = "Large"
}

/// The Focus states the driver switches between; any other active Focus (Work, Sleep, a scheduled one) makes `setFocus`
/// refuse instead of turning it off.
enum FocusState: String, Codable, Equatable {
    /// No Focus is active.
    case off
    /// Do Not Disturb is active.
    case doNotDisturb
}

/// The Focus Control Center shows.
enum FocusObservation: Codable, Equatable {
    /// No Focus or Do Not Disturb.
    case state(FocusState)
    /// A Focus other than Do Not Disturb is active (the owner's, which the driver never switches); its name is kept.
    case otherFocusActive(name: String)
}

/// What `restoreAll` did with each journal entry.
struct RestoreReport: Codable, Equatable {
    /// Settings put back to their journaled value.
    let restored: [SettingValue]
    /// Settings whose target no longer exists (no such background item, no Notifications page for the application),
    /// removed from the journal without a change.
    let dropped: [SettingValue]
    /// Settings that could not be put back; they stay journaled.
    let remaining: [UnrestoredSetting]
}

/// A journaled setting that `restoreAll` could not put back.
struct UnrestoredSetting: Codable, Equatable {
    /// The setting with the value it should have.
    let setting: SettingValue
    /// Why it could not be restored.
    let reason: String
}

/// Whether the driver removed an application's entry from System Settings > Notifications.
enum RemovalOutcome: String, Codable, Equatable {
    /// The removal button of the application's page was pressed and confirmed, and the entry is gone.
    case removed
    /// The application's page offers no removal button.
    case notOffered
}

/// The presence of one bundle's processes, now.
struct PresenceReport: Codable, Equatable {
    /// Every process of the bundle's executable.
    let processes: [ProcessPresence]
    /// The Dock tiles of the bundle.
    let dockTiles: DockTileObservation
    /// The process owning the menu bar, if it belongs to the bundle.
    let menuBarOwner: Int32?
    /// The frontmost application.
    let frontmost: RunningIdentity?
}

/// One process of a watched bundle.
struct ProcessPresence: Codable, Equatable {
    /// Its pid.
    let pid: Int32
    /// Its activation policy as `NSRunningApplication` reports it; a regular application has a switcher entry.
    let policy: PolicyObservation
    /// LaunchServices' application type (`lsappinfo`: Foreground, UIElement, BackgroundOnly), absent when
    /// LaunchServices does not know the process.
    let launchServicesType: String?
    /// Its on-screen windows at the normal window layer.
    let windows: Int
    /// Its on-screen status-bar windows (menu-bar extras).
    let statusItems: Int
}

/// An activation policy, or that `NSRunningApplication` does not resolve the pid.
enum PolicyObservation: String, Codable, Equatable {
    /// `.regular`: Dock tile, menu bar, app switcher.
    case regular
    /// `.accessory`.
    case accessory
    /// `.prohibited`.
    case prohibited
    /// `NSRunningApplication(processIdentifier:)` returned nothing.
    case unresolved
}

/// The Dock tiles of a bundle, which only the Accessibility API can read.
enum DockTileObservation: Codable, Equatable {
    /// The number of Dock items whose URL is the bundle and that show it running (`AXIsApplicationRunning`).
    case observed(count: Int)
    /// The Dock could not be read; the reason is kept.
    case notObservable(reason: String)
}

/// The maxima of presence samples taken over a while.
struct PresenceSummary: Codable, Equatable {
    /// Samples taken.
    let samples: Int
    /// Every pid of the bundle seen.
    let pidsSeen: [Int32]
    /// The most processes at once.
    let maxProcesses: Int
    /// The most regular (app-switcher) processes at once.
    let maxSwitcherEntries: Int
    /// The most Dock tiles at once.
    let maxDockTiles: DockTileObservation
    /// The most normal-layer windows of all processes at once.
    let maxWindows: Int
    /// Every pid of the bundle that owned the menu bar in a sample.
    let menuBarOwners: [Int32]
    /// Every frontmost pid seen, in order of first appearance.
    let frontmostPids: [Int32]
}

/// An on-screen window of a process that shows Keychain or authentication dialogs.
struct DialogWindow: Codable, Equatable {
    /// The owning process's name (`SecurityAgent`, `coreautha`, `UserNotificationCenter`).
    let ownerName: String
    /// The owning process.
    let pid: Int32
    /// The window layer.
    let layer: Int
    /// The window server's number of the window, unique while it exists: a check compares it with the dialogs that
    /// were on screen before it started, which it cannot have caused.
    let windowNumber: Int
    /// The texts of the owning process's windows, read through the Accessibility API (empty without the grant).
    let texts: [String]
}
