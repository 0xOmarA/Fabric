// One JSON value per line of the test driver's requests.jsonl and responses.jsonl (PN 4.2, ES 1.13.7).
// Only data crosses this boundary. Both processes use these types without linking the driver's platform code.

/// One command from the suite, with the time the driver may spend on it.
package struct DriverRequest: Codable, Equatable, Sendable {
    /// Echoed by the response so the suite matches answers to questions.
    package let id: String
    /// How long the driver may work on the command before it answers `timedOut`.
    package let timeoutMilliseconds: Int
    /// What to do.
    package let command: DriverCommand

    /// Pairs a command with its correlation ID and time budget in milliseconds.
    package init(id: String, timeoutMilliseconds: Int, command: DriverCommand) {
        self.id = id
        self.timeoutMilliseconds = timeoutMilliseconds
        self.command = command
    }
}

/// The answer to one request; the driver also writes one unsolicited response with id `hello` at start.
package struct DriverResponse: Codable, Equatable, Sendable {
    /// The id of the request answered, or `hello` for the start-up status.
    package let id: String
    /// The outcome.
    package let result: DriverResult

    /// Use the request ID for a reply, or "hello" for the initial status.
    package init(id: String, result: DriverResult) {
        self.id = id
        self.result = result
    }
}

/// What the suite asks the driver to do. Commands that read or press another application's interface need the
/// Accessibility grant and answer `accessibilityNotGranted` without it; `capture` needs the Screen Recording grant and
/// answers `screenRecordingNotGranted` without it; every interface step and `capture` answer `screenLocked` while the
/// screen is locked; `status`, `presence`, `watchPresence`, `openApplication`, `systemDialogs`, `restoreAll` (with
/// nothing journaled) and `quit` need neither grant.
package enum DriverCommand: Codable, Equatable, Sendable {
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
package struct NotificationMatch: Codable, Equatable, Sendable {
    /// The posting application's display name, as Notification Center shows it.
    package let appName: String
    /// Text the notification's title or body contains (the probe puts the notification identifier in its body).
    package let text: String

    /// Limits a text match to notifications from the named application.
    package init(appName: String, text: String) {
        self.appName = appName
        self.text = text
    }
}

/// Where a notification may be looked for.
package enum NotificationScope: String, Codable, Equatable, Sendable {
    /// Only on-screen banners and alerts.
    case banner
    /// Banners first, then the Notification Center history, which the driver opens through the clock and closes.
    case bannerOrNotificationCenter
}

/// An application whose presence is reported.
package struct PresenceTarget: Codable, Equatable, Sendable {
    /// Its bundle identifier.
    package let bundleIdentifier: String
    /// Its bundle folder, which tells this copy's processes and Dock tiles from other copies'.
    package let bundlePath: String

    /// Identifies a specific installation, including when two copies have the same bundle ID.
    package init(bundleIdentifier: String, bundlePath: String) {
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
    }
}

/// A mouse gesture `pointer` posts.
package struct PointerGesture: Codable, Equatable, Sendable {
    /// What the gesture is.
    package let kind: PointerKind
    /// Where it starts, in screen points from the main display's left edge.
    package let x: Double
    /// Where it starts, in screen points from the main display's top edge.
    package let y: Double
    /// How far a drag moves the pointer along x; nothing for a double click.
    package let dx: Double
    /// How far a drag moves the pointer along y (down is positive); nothing for a double click.
    package let dy: Double

    /// Takes screen points from the top left and a displacement for drags.
    package init(kind: PointerKind, x: Double, y: Double, dx: Double, dy: Double) {
        self.kind = kind
        self.x = x
        self.y = y
        self.dx = dx
        self.dy = dy
    }
}

/// The gestures `pointer` posts.
package enum PointerKind: String, Codable, Equatable, Sendable {
    /// The left button pressed at the start, moved by `dx` and `dy` in steps, released there.
    case drag
    /// Two left clicks at the start, the second counted as a double click.
    case doubleClick
}

/// Presence sampling after an action.
package struct PresenceWatch: Codable, Equatable, Sendable {
    /// The application watched.
    package let target: PresenceTarget
    /// How long to sample.
    package let milliseconds: Int

    /// Specifies which installation to sample and how long to continue after the action.
    package init(target: PresenceTarget, milliseconds: Int) {
        self.target = target
        self.milliseconds = milliseconds
    }
}

/// The two buttons of the notification permission prompt.
package enum PermissionAnswer: String, Codable, Equatable, Sendable {
    /// "Allow".
    case allow
    /// "Don't Allow".
    case dontAllow
}

/// The state of a switch or checkbox.
package enum SwitchState: String, Codable, Equatable, Sendable {
    /// Switched on, checked.
    case on
    /// Switched off, unchecked.
    case off
}

/// An application as System Settings > Notifications lists it.
package struct AppReference: Codable, Equatable, Sendable {
    /// The display name in the list.
    package let name: String
    /// The bundle identifier, which deep-links to the application's page.
    package let bundleIdentifier: String

    /// Pairs the name visible in Settings with the bundle ID that identifies the app.
    package init(name: String, bundleIdentifier: String) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }
}

/// One notification setting of an application, with the value to set (or the value it had).
package enum NotificationSetting: Codable, Equatable, Sendable {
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
package enum AlertStyle: String, Codable, Equatable, Sendable {
    /// "None": delivered to Notification Center only.
    case none
    /// "Banners": shown and dismissed automatically.
    case banners
    /// "Alerts": shown until dismissed.
    case alerts
}

/// The application tree `dumpTree` reads and what opens the surface first.
package struct TreeDumpTarget: Codable, Equatable, Sendable {
    /// Where the dump starts.
    package let root: DumpRoot
    /// What the driver does before the dump; it is undone afterwards.
    package let preparation: DumpPreparation
    /// The deepest level dumped below each window.
    package let maxDepth: Int

    /// Specifies the root and depth to read after preparing the requested surface.
    package init(root: DumpRoot, preparation: DumpPreparation, maxDepth: Int) {
        self.root = root
        self.preparation = preparation
        self.maxDepth = maxDepth
    }
}

/// Where `dumpTree` starts.
package enum DumpRoot: Codable, Equatable, Sendable {
    /// The application element of the first running process of this bundle, its extras menu bar and its windows.
    case application(bundleIdentifier: String)
    /// The element drawn at this point of the screen (top-left origin, in points), preceded by its ancestors.
    case elementAt(x: Double, y: Double)
}

/// What the driver does before `dumpTree` reads a tree.
package enum DumpPreparation: Codable, Equatable, Sendable {
    /// Nothing: the tree as it is.
    case nothing
    /// Open this `x-apple.systempreferences:` URL (System Settings is quit afterwards).
    case openURL(String)
    /// Press the menu-bar extra with this identifier (`com.apple.menuextra.clock`), pressed again afterwards.
    case pressMenuExtra(identifier: String)
}

/// How `openApplication` asks LaunchServices.
package enum OpenMode: String, Codable, Equatable, Sendable {
    /// As Finder and the Dock do: an already running instance of the bundle may receive the open instead.
    case likeFinder
    /// Always a new instance (`open -n`).
    case newInstance
}

/// The outcome of one command.
package enum DriverResult: Codable, Equatable, Sendable {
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
package struct WindowCaptureReport: Codable, Equatable, Sendable {
    /// The PNG's path.
    package let path: String
    /// Its width in pixels.
    package let pixelWidth: Int
    /// Its height in pixels.
    package let pixelHeight: Int
    /// The display's points-to-pixels scale.
    package let scale: Double
    /// The window's width in points.
    package let frameWidth: Double
    /// The window's height in points.
    package let frameHeight: Double

    /// Keeps the image dimensions in pixels separate from the window size in points.
    package init(path: String, pixelWidth: Int, pixelHeight: Int, scale: Double, frameWidth: Double, frameHeight: Double) {
        self.path = path
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
    }
}

/// The driver process, its two grants and the screen's state, read once at start (`hello`) and on every `status`, so a
/// run confirms both grants before its first step and the owner is never asked twice (DESIGN.md 4.4).
package struct DriverStatus: Codable, Equatable, Sendable {
    /// The driver's pid, so the suite notices when it exits.
    package let pid: Int32
    /// Whether `AXIsProcessTrustedWithOptions` trusts the driver.
    package let accessibility: AccessibilityTrust
    /// The one-time step that grants the trust, also when it is already granted.
    package let instruction: String
    /// Whether `CGPreflightScreenCaptureAccess` lets the driver capture the screen.
    package let screenRecording: ScreenRecordingTrust
    /// The one-time step that grants Screen Recording, also when it is already granted.
    package let screenRecordingInstruction: String
    /// Whether the screen is locked now.
    package let screen: ScreenState
    /// The driver's bundle folder.
    package let bundlePath: String
    /// The machine-wide settings journal file, so the runner can check it is the one its lock covers and name it.
    package let journalPath: String
    /// The settings journal now: what the driver changed and has not restored yet.
    package let journal: JournalContents

    /// Reports the grants and journal of the process that actually answered.
    package init(
        pid: Int32,
        accessibility: AccessibilityTrust,
        instruction: String,
        screenRecording: ScreenRecordingTrust,
        screenRecordingInstruction: String,
        screen: ScreenState,
        bundlePath: String,
        journalPath: String,
        journal: JournalContents
    ) {
        self.pid = pid
        self.accessibility = accessibility
        self.instruction = instruction
        self.screenRecording = screenRecording
        self.screenRecordingInstruction = screenRecordingInstruction
        self.screen = screen
        self.bundlePath = bundlePath
        self.journalPath = journalPath
        self.journal = journal
    }
}

/// What the settings journal holds.
package enum JournalContents: Codable, Equatable, Sendable {
    /// The journaled settings, oldest first, each with the value to restore; empty when nothing is changed.
    case entries(settings: [SettingValue])
    /// The journal exists but cannot be read or holds a line that does not decode; the reason is kept.
    case unreadable(reason: String)
}

/// Whether the driver may use the Accessibility API.
package enum AccessibilityTrust: String, Codable, Equatable, Sendable {
    /// Trusted.
    case granted
    /// Not trusted.
    case notGranted
}

/// Whether the driver may capture the screen with ScreenCaptureKit.
package enum ScreenRecordingTrust: String, Codable, Equatable, Sendable {
    /// Granted.
    case granted
    /// Not granted.
    case notGranted
}

/// Whether the login session's screen is locked.
package enum ScreenState: String, Codable, Equatable, Sendable {
    /// Unlocked: windows, banners and System Settings show.
    case unlocked
    /// Locked: nothing on screen can be read or captured.
    case locked
}

/// Where a notification was found.
package enum NotificationPlace: String, Codable, Equatable, Sendable {
    /// An on-screen banner or alert.
    case banner
    /// The Notification Center history.
    case notificationCenter
}

/// A notification the driver found.
package struct NotificationSighting: Codable, Equatable, Sendable {
    /// Where it was.
    package let place: NotificationPlace
    /// The texts of its element and descendants.
    package let texts: [String]
    /// Its action names as Accessibility lists them.
    package let actions: [String]

    /// Records the visible text and available actions at the location of the match.
    package init(place: NotificationPlace, texts: [String], actions: [String]) {
        self.place = place
        self.texts = texts
        self.actions = actions
    }
}

/// What an action on a notification did.
package struct ActionOutcome: Codable, Equatable, Sendable {
    /// Where the notification was.
    package let place: NotificationPlace
    /// The Accessibility action or button that was pressed last.
    package let pressed: String
    /// The frontmost application right after the action and any watch.
    package let frontmost: RunningIdentity?
    /// The presence observed after the action, when a watch was asked for.
    package let presence: PresenceSummary?

    /// Includes the frontmost application and any samples requested for this action.
    package init(place: NotificationPlace, pressed: String, frontmost: RunningIdentity?, presence: PresenceSummary?) {
        self.place = place
        self.pressed = pressed
        self.frontmost = frontmost
        self.presence = presence
    }
}

/// A running application.
package struct RunningIdentity: Codable, Equatable, Sendable {
    /// Its pid.
    package let pid: Int32
    /// Its bundle identifier, absent for a process without one.
    package let bundleIdentifier: String?

    /// Distinguishes separate launches of the same application by process ID.
    package init(pid: Int32, bundleIdentifier: String?) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
    }
}

/// An answered permission prompt.
package struct PromptOutcome: Codable, Equatable, Sendable {
    /// The answer given.
    package let answer: PermissionAnswer
    /// The prompt's texts.
    package let texts: [String]

    /// Preserves the prompt text alongside the answer for the caller to check.
    package init(answer: PermissionAnswer, texts: [String]) {
        self.answer = answer
        self.texts = texts
    }
}

/// A row of "Allow in the Background".
package struct LoginItemObservation: Codable, Equatable, Sendable {
    /// The name of `names` that matched.
    package let matchedName: String
    /// Every text of the row (name, subtitle).
    package let texts: [String]
    /// The row's icon.
    package let icon: IconObservation
    /// The switch's state.
    package let state: SwitchState

    /// Records which name matched together with the icon and switch observed on that row.
    package init(matchedName: String, texts: [String], icon: IconObservation, state: SwitchState) {
        self.matchedName = matchedName
        self.texts = texts
        self.icon = icon
        self.state = state
    }
}

/// Whether a row shows an icon.
package enum IconObservation: Codable, Equatable, Sendable {
    /// An image element, with its accessibility description (often empty).
    case image(description: String)
    /// No image element in the row.
    case absent
}

/// A journaled change of a setting.
package struct SettingChange: Codable, Equatable, Sendable {
    /// What was changed, with the value it had before.
    package let previous: SettingValue
    /// The value it has now.
    package let current: SettingValue

    /// Reports the value to restore and the value seen after the change.
    package init(previous: SettingValue, current: SettingValue) {
        self.previous = previous
        self.current = current
    }
}

/// A setting with its value.
package enum SettingValue: Codable, Equatable, Sendable {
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
package enum DisplaySetting: Codable, Equatable, Sendable {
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
package enum GlassTint: Codable, Equatable, Sendable {
    /// At its minimum: the clear end.
    case clear
    /// At its maximum: the tinted end.
    case tinted
    /// Between the ends, at this value of the slider's own scale; only ever a journaled previous value.
    case between(Double)
}

/// The sidebar icon sizes of Appearance, as its pop-up menu names them.
package enum SidebarIconSize: String, Codable, Equatable, CaseIterable, Sendable {
    /// "Small".
    case small = "Small"
    /// "Medium", the default.
    case medium = "Medium"
    /// "Large".
    case large = "Large"
}

/// The Focus states the driver switches between; any other active Focus (Work, Sleep, a scheduled one) makes `setFocus`
/// refuse instead of turning it off.
package enum FocusState: String, Codable, Equatable, Sendable {
    /// No Focus is active.
    case off
    /// Do Not Disturb is active.
    case doNotDisturb
}

/// The Focus Control Center shows.
package enum FocusObservation: Codable, Equatable, Sendable {
    /// No Focus or Do Not Disturb.
    case state(FocusState)
    /// A Focus other than Do Not Disturb is active (the owner's, which the driver never switches); its name is kept.
    case otherFocusActive(name: String)
}

/// What `restoreAll` did with each journal entry.
package struct RestoreReport: Codable, Equatable, Sendable {
    /// Settings put back to their journaled value.
    package let restored: [SettingValue]
    /// Settings whose target no longer exists (no such background item, no Notifications page for the application),
    /// removed from the journal without a change.
    package let dropped: [SettingValue]
    /// Settings that could not be put back; they stay journaled.
    package let remaining: [UnrestoredSetting]

    /// Separates restored entries from vanished targets and settings that still need a retry.
    package init(restored: [SettingValue], dropped: [SettingValue], remaining: [UnrestoredSetting]) {
        self.restored = restored
        self.dropped = dropped
        self.remaining = remaining
    }
}

/// A journaled setting that `restoreAll` could not put back.
package struct UnrestoredSetting: Codable, Equatable, Sendable {
    /// The setting with the value it should have.
    package let setting: SettingValue
    /// Why it could not be restored.
    package let reason: String

    /// Keeps the value needed to retry with the reason this attempt failed.
    package init(setting: SettingValue, reason: String) {
        self.setting = setting
        self.reason = reason
    }
}

/// Whether the driver removed an application's entry from System Settings > Notifications.
package enum RemovalOutcome: String, Codable, Equatable, Sendable {
    /// The removal button of the application's page was pressed and confirmed, and the entry is gone.
    case removed
    /// The application's page offers no removal button.
    case notOffered
}

/// The presence of one bundle's processes, now.
package struct PresenceReport: Codable, Equatable, Sendable {
    /// Every process of the bundle's executable.
    package let processes: [ProcessPresence]
    /// The Dock tiles of the bundle.
    package let dockTiles: DockTileObservation
    /// The process owning the menu bar, if it belongs to the bundle.
    package let menuBarOwner: Int32?
    /// The frontmost application.
    package let frontmost: RunningIdentity?

    /// Groups observations from one sample, including unavailable Dock or focus information.
    package init(processes: [ProcessPresence], dockTiles: DockTileObservation, menuBarOwner: Int32?, frontmost: RunningIdentity?) {
        self.processes = processes
        self.dockTiles = dockTiles
        self.menuBarOwner = menuBarOwner
        self.frontmost = frontmost
    }
}

/// One process of a watched bundle.
package struct ProcessPresence: Codable, Equatable, Sendable {
    /// Its pid.
    package let pid: Int32
    /// Its activation policy as `NSRunningApplication` reports it; a regular application has a switcher entry.
    package let policy: PolicyObservation
    /// LaunchServices' application type (`lsappinfo`: Foreground, UIElement, BackgroundOnly), absent when
    /// LaunchServices does not know the process.
    package let launchServicesType: String?
    /// Its on-screen windows at the normal window layer.
    package let windows: Int
    /// Its on-screen status-bar windows (menu-bar extras).
    package let statusItems: Int

    /// Reports one process even if it has no visible windows or status items.
    package init(pid: Int32, policy: PolicyObservation, launchServicesType: String?, windows: Int, statusItems: Int) {
        self.pid = pid
        self.policy = policy
        self.launchServicesType = launchServicesType
        self.windows = windows
        self.statusItems = statusItems
    }
}

/// An activation policy, or that `NSRunningApplication` does not resolve the pid.
package enum PolicyObservation: String, Codable, Equatable, Sendable {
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
package enum DockTileObservation: Codable, Equatable, Sendable {
    /// The number of Dock items whose URL is the bundle and that show it running (`AXIsApplicationRunning`).
    case observed(count: Int)
    /// The Dock could not be read; the reason is kept.
    case notObservable(reason: String)
}

/// The maxima of presence samples taken over a while.
package struct PresenceSummary: Codable, Equatable, Sendable {
    /// Samples taken.
    package let samples: Int
    /// Every pid of the bundle seen.
    package let pidsSeen: [Int32]
    /// The most processes at once.
    package let maxProcesses: Int
    /// The most regular (app-switcher) processes at once.
    package let maxSwitcherEntries: Int
    /// The most Dock tiles at once.
    package let maxDockTiles: DockTileObservation
    /// The most normal-layer windows of all processes at once.
    package let maxWindows: Int
    /// Every pid of the bundle that owned the menu bar in a sample.
    package let menuBarOwners: [Int32]
    /// Every frontmost pid seen, in order of first appearance.
    package let frontmostPids: [Int32]

    /// Keeps peak counts and distinct process IDs across the sampling interval.
    package init(
        samples: Int,
        pidsSeen: [Int32],
        maxProcesses: Int,
        maxSwitcherEntries: Int,
        maxDockTiles: DockTileObservation,
        maxWindows: Int,
        menuBarOwners: [Int32],
        frontmostPids: [Int32]
    ) {
        self.samples = samples
        self.pidsSeen = pidsSeen
        self.maxProcesses = maxProcesses
        self.maxSwitcherEntries = maxSwitcherEntries
        self.maxDockTiles = maxDockTiles
        self.maxWindows = maxWindows
        self.menuBarOwners = menuBarOwners
        self.frontmostPids = frontmostPids
    }
}

/// An on-screen window of a process that shows Keychain or authentication dialogs.
package struct DialogWindow: Codable, Equatable, Sendable {
    /// The owning process's name (`SecurityAgent`, `coreautha`, `UserNotificationCenter`).
    package let ownerName: String
    /// The owning process.
    package let pid: Int32
    /// The window layer.
    package let layer: Int
    /// The window server's number of the window, unique while it exists: a check compares it with the dialogs that
    /// were on screen before it started, which it cannot have caused.
    package let windowNumber: Int
    /// The texts of the owning process's windows, read through the Accessibility API (empty without the grant).
    package let texts: [String]

    /// Identifies a dialog by window number even when another window shows the same text.
    package init(ownerName: String, pid: Int32, layer: Int, windowNumber: Int, texts: [String]) {
        self.ownerName = ownerName
        self.pid = pid
        self.layer = layer
        self.windowNumber = windowNumber
        self.texts = texts
    }
}
