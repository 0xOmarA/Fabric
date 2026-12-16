internal import AppKit
internal import FabricCore
internal import FabricTestChannel
internal import os

/// Performs one driver command on the main thread and produces its result.
///
/// Commands that read or press another application's interface first check the Accessibility trust and answer
/// `accessibilityNotGranted` with the owner's one-time instruction when it is missing, so nothing hangs waiting for an
/// interface it cannot read. Every change of a setting is journaled before it is made.
struct CommandExecutor {
    /// The driver's bundle, named in the one-time instruction.
    let bundleURL: URL
    /// The journal of changed settings.
    let journal: SettingsJournal

    /// The bundle folder as a plain path, without a trailing slash.
    var bundlePath: String {
        bundleURL.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
    }

    /// The one-time instruction for this bundle.
    var instruction: String {
        AccessibilityTrustCheck.instruction(bundlePath: bundlePath)
    }

    /// The `status` report.
    var status: DriverStatus {
        let contents: JournalContents
        do {
            contents = .entries(settings: try journal.entries())
        } catch {
            contents = .unreadable(reason: String(describing: error))
        }
        return DriverStatus(
            pid: ProcessInfo.processInfo.processIdentifier, accessibility: AccessibilityTrustCheck.current(),
            instruction: instruction, screenRecording: ScreenRecordingCheck.current(),
            screenRecordingInstruction: ScreenRecordingCheck.instruction(bundlePath: bundlePath), screen: ScreenLockCheck.current(),
            bundlePath: bundlePath, journalPath: journal.file.path(percentEncoded: false), journal: contents)
    }

    /// Performs `request` within its deadline.
    func perform(_ request: DriverRequest) -> DriverResult {
        let deadline = Deadline.after(milliseconds: request.timeoutMilliseconds)
        switch request.command {
        case .status:
            return .status(report: status)
        case .presence(let target):
            return .presence(report: PresenceObserver.report(target, within: deadline))
        case .watchPresence(let watch):
            return .presenceSummary(summary: PresenceObserver.watch(watch, within: deadline))
        case .openApplication(let path, let mode):
            return ApplicationOpener.open(path: path, mode: mode, deadline: deadline)
        case .systemDialogs:
            return .dialogs(windows: SystemDialogs.current())
        case .restoreAll:
            return restoreAll(deadline: deadline)
        case .quit:
            return .quitting
        case .capture(let number, let path):
            guard ScreenLockCheck.current() == .unlocked else {
                return .screenLocked(instruction: ScreenLockCheck.instruction)
            }
            return WindowCapture.capture(windowNumber: number, path: path, deadline: deadline)
        case .findNotification, .clickNotification, .pressNotificationAction, .replyToNotification, .awaitBannerGone,
            .answerPermissionPrompt, .readLoginItem, .setLoginItem, .setNotificationSetting,
            .removeNotificationSettings, .setFocus, .readFocus, .setDisplaySetting, .dumpTree, .pointer:
            guard AccessibilityTrustCheck.current() == .granted else {
                return .accessibilityNotGranted(instruction: instruction)
            }
            guard ScreenLockCheck.current() == .unlocked else {
                return .screenLocked(instruction: ScreenLockCheck.instruction)
            }
            return performTrusted(request.command, deadline: deadline)
        }
    }

    /// The commands that need the Accessibility grant.
    private func performTrusted(_ command: DriverCommand, deadline: Deadline) -> DriverResult {
        switch command {
        case .findNotification(let match, let scope):
            NotificationCenterUI.withNotification(match, scope: scope, deadline: deadline) {
                .notification(sighting: $0.sighting(within: deadline))
            }
        case .clickNotification(let match, let scope, let watch):
            act(on: match, scope: scope, watch: watch, deadline: deadline) { found in
                NotificationCenterUI.click(found)
            }
        case .pressNotificationAction(let match, let scope, let action, let watch):
            act(on: match, scope: scope, watch: watch, deadline: deadline) { found in
                NotificationCenterUI.press(action, on: found, deadline: deadline)
            }
        case .replyToNotification(let match, let scope, let text, let watch):
            act(on: match, scope: scope, watch: watch, deadline: deadline) { found in
                NotificationCenterUI.reply(text, on: found, deadline: deadline)
            }
        case .awaitBannerGone(let match):
            deadline.poll { NotificationCenterUI.bannerShown(match, within: deadline) || deadline.hasPassed ? nil : true } == nil
                ? .timedOut(stage: "waiting for the banner showing \"\(match.text)\" to disappear") : .bannerGone
        case .answerPermissionPrompt(let appName, let answer):
            NotificationCenterUI.answerPermissionPrompt(appName: appName, answer: answer, deadline: deadline)
        case .readLoginItem(let names):
            SettingsCommands.readLoginItem(names: names, deadline: deadline)
        case .setLoginItem(let names, let state):
            SettingsCommands.setLoginItem(names: names, state: state, deadline: deadline, journal: journal)
        case .setNotificationSetting(let app, let setting):
            SettingsCommands.setNotificationSetting(app: app, setting: setting, deadline: deadline, journal: journal)
        case .removeNotificationSettings(let app):
            SettingsCommands.removeNotificationSettings(app: app, deadline: deadline)
        case .setFocus(let state):
            SettingsCommands.setFocus(state, deadline: deadline, journal: journal)
        case .readFocus:
            SettingsCommands.readFocus(deadline: deadline)
        case .setDisplaySetting(let setting):
            DisplaySettingsUI.set(setting, deadline: deadline, journal: journal)
        case .dumpTree(let target):
            TreeDump.dump(target, deadline: deadline)
        case .pointer(let gesture):
            PointerEvents.post(gesture)
        case .status, .presence, .watchPresence, .openApplication, .systemDialogs, .restoreAll, .quit, .capture:
            .failed(reason: "\(command) does not need the Accessibility grant")
        }
    }

    /// Finds the notification, performs `press` on it, then watches the presence and reads the frontmost application.
    private func act(
        on match: NotificationMatch, scope: NotificationScope, watch: PresenceWatch?, deadline: Deadline,
        _ press: (FoundNotification) -> PressOutcome
    ) -> DriverResult {
        NotificationCenterUI.withNotification(match, scope: scope, deadline: deadline) { found in
            let outcome = press(found)
            guard case .pressed(let pressed) = outcome else {
                return outcome.failure ?? .failed(reason: "\(outcome)")
            }
            let presence = watch.map { PresenceObserver.watch($0, within: deadline) }
            let frontmost = NSWorkspace.shared.frontmostApplication.map {
                RunningIdentity(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
            }
            return .acted(outcome: ActionOutcome(place: found.place, pressed: pressed, frontmost: frontmost, presence: presence))
        }
    }

    /// Restores every journaled setting, newest first. An entry whose target no longer exists (the settings command
    /// answers `notFound`: the background item or the application's page is gone from a loaded pane) is dropped and
    /// logged; an entry that could not be restored stays journaled and is reported, so the runner can name it.
    private func restoreAll(deadline: Deadline) -> DriverResult {
        let entries: [SettingValue]
        do {
            entries = try journal.entries()
        } catch {
            return .failed(reason: "the journal cannot be read: \(error)")
        }
        guard !entries.isEmpty else {
            return .restored(report: RestoreReport(restored: [], dropped: [], remaining: []))
        }
        guard AccessibilityTrustCheck.current() == .granted else {
            return .accessibilityNotGranted(instruction: instruction)
        }
        guard ScreenLockCheck.current() == .unlocked else {
            return .screenLocked(instruction: ScreenLockCheck.instruction)
        }
        let attempts = entries.reversed().map { entry in
            RestoreAttempt(setting: entry, outcome: EntryRestoration(SettingsCommands.apply(entry, deadline: deadline)))
        }
        let report = RestoreReport(attempts: attempts)
        attempts.forEach(Self.log)
        do {
            try journal.replace(with: report.remaining.reversed().map(\.setting))
        } catch {
            return .failed(reason: "the journal cannot be rewritten: \(error)")
        }
        return .restored(report: report)
    }

    /// Logs one restore attempt; a dropped entry is a notice, an entry left journaled an error.
    private static func log(_ attempt: RestoreAttempt) {
        let setting = String(describing: attempt.setting)
        switch attempt.outcome {
        case .restored:
            Log.platform.notice("test driver restored \(setting, privacy: .public)")
        case .dropped(let why):
            Log.platform.notice(
                "test driver dropped \(setting, privacy: .public): its target is gone (\(why, privacy: .public))")
        case .unrestored(let why):
            Log.platform.error("test driver could not restore \(setting, privacy: .public): \(why, privacy: .public)")
        }
    }
}

/// One journal entry and what restoring it did.
struct RestoreAttempt {
    /// The journaled setting, with the value to put back.
    let setting: SettingValue
    /// What happened.
    let outcome: EntryRestoration
}

/// What restoring one journal entry did.
enum EntryRestoration {
    /// The setting has its journaled value again.
    case restored
    /// The setting's target no longer exists; the reason names what was looked for.
    case dropped(String)
    /// The setting could not be restored; the reason is the settings command's answer.
    case unrestored(String)

    /// Classifies the answer of the settings command that put the value back.
    init(_ result: DriverResult) {
        switch result {
        case .notFound(let what):
            self = .dropped(what)
        case .accessibilityNotGranted, .timedOut, .failed, .screenRecordingNotGranted, .screenLocked:
            self = .unrestored(String(describing: result))
        case .status, .notification, .acted, .bannerGone, .promptAnswered, .loginItem, .changed, .removal, .presence,
            .presenceSummary, .opened, .dialogs, .tree, .focus, .restored, .quitting, .captured, .pointed:
            self = .restored
        }
    }
}

/// Building the report from the attempts.
extension RestoreReport {
    /// The report of `attempts`, each list in the order of the attempts (newest entry first).
    init(attempts: [RestoreAttempt]) {
        self.init(
            restored: attempts.compactMap { attempt in
                guard case .restored = attempt.outcome else {
                    return nil
                }
                return attempt.setting
            },
            dropped: attempts.compactMap { attempt in
                guard case .dropped = attempt.outcome else {
                    return nil
                }
                return attempt.setting
            },
            remaining: attempts.compactMap { attempt in
                guard case .unrestored(let reason) = attempt.outcome else {
                    return nil
                }
                return UnrestoredSetting(setting: attempt.setting, reason: reason)
            })
    }
}

/// Path text helpers of the driver.
extension String {
    /// The string without trailing copies of `suffix`.
    func trimmingSuffix(_ suffix: Character) -> String {
        String(reversed().drop { $0 == suffix }.reversed())
    }
}

/// `openApplication`: LaunchServices opens a bundle, as Finder and the Dock do or as `open -n` does, passing on the
/// driver's window-screen request and signpost switch (`LaunchForwarding`), which LaunchServices would otherwise drop.
/// The opened app is activated, as Finder's open activates it, only while the run does not ask for the built-in display
/// (`WindowScreenRequest.allowsActivation`): an activation takes the person's focus.
enum ApplicationOpener {
    /// Opens the bundle at `path` and waits for LaunchServices' answer.
    static func open(path: String, mode: OpenMode, deadline: Deadline) -> DriverResult {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = WindowScreenRequest.allowsActivation(ProcessInfo.processInfo.environment)
        configuration.createsNewApplicationInstance = mode == .newInstance
        configuration.environment = LaunchForwarding.variables()
        let answer = LaunchAnswer()
        NSWorkspace.shared.openApplication(at: URL(filePath: path, directoryHint: .isDirectory), configuration: configuration) {
            application, error in
            let result: DriverResult = application.map { .opened(pid: $0.processIdentifier) }
                ?? .failed(reason: "LaunchServices refused \(path): \(error.map { String(describing: $0) } ?? "no error")")
            DispatchQueue.main.async {
                answer.result = result
            }
        }
        return deadline.poll { answer.result } ?? .timedOut(stage: "waiting for LaunchServices to open \(path)")
    }
}

/// The completion of an `openApplication` call, read by the waiting command on the main thread.
final class LaunchAnswer {
    /// The result once LaunchServices answered.
    var result: DriverResult?
}

/// Windows of the processes that show Keychain and authentication dialogs (EI K12, K13, PN-P5: a Keychain access that
/// would need the user shows one of these).
enum SystemDialogs {
    /// The processes that draw such dialogs.
    static let owners: Set<String> = ["SecurityAgent", "coreautha", "UserNotificationCenter"]

    /// Their on-screen windows now, each with the texts its process shows. `UserNotificationCenter` also draws the
    /// privacy prompts of any application (a removable-volume prompt of the terminal running the tests), so the texts
    /// tell a check whose dialog it is, and the window number tells it whether the window was there before it started.
    static func current() -> [DialogWindow] {
        let deadline = Deadline.after(milliseconds: 2000)
        return WindowCensus.current().windows.filter { owners.contains($0.ownerName) }.map { window in
            DialogWindow(
                ownerName: window.ownerName, pid: window.pid, layer: window.layer, windowNumber: window.number,
                texts: AXNode.application(window.pid).windows.flatMap { $0.allTexts(within: deadline) })
        }
    }
}
