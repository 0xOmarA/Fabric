internal import AppKit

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
        DriverStatus(
            pid: ProcessInfo.processInfo.processIdentifier, accessibility: AccessibilityTrustCheck.current(),
            instruction: instruction, bundlePath: bundlePath)
    }

    /// Performs `request` within its deadline.
    func perform(_ request: DriverRequest) -> DriverResult {
        let deadline = Deadline.after(milliseconds: request.timeoutMilliseconds)
        switch request.command {
        case .status:
            return .status(report: status)
        case .presence(let target):
            return .presence(report: PresenceObserver.report(target))
        case .watchPresence(let watch):
            return .presenceSummary(summary: PresenceObserver.watch(watch))
        case .openApplication(let path, let mode):
            return ApplicationOpener.open(path: path, mode: mode, deadline: deadline)
        case .systemDialogs:
            return .dialogs(windows: SystemDialogs.current())
        case .restoreAll:
            return restoreAll(deadline: deadline)
        case .quit:
            return .quitting
        case .findNotification, .clickNotification, .pressNotificationAction, .replyToNotification, .awaitBannerGone,
            .answerPermissionPrompt, .readLoginItem, .setLoginItem, .setNotificationSetting,
            .removeNotificationSettings, .setFocus:
            guard AccessibilityTrustCheck.current() == .granted else {
                return .accessibilityNotGranted(instruction: instruction)
            }
            return performTrusted(request.command, deadline: deadline)
        }
    }

    /// The commands that need the Accessibility grant.
    private func performTrusted(_ command: DriverCommand, deadline: Deadline) -> DriverResult {
        switch command {
        case .findNotification(let match, let scope):
            NotificationCenterUI.withNotification(match, scope: scope, deadline: deadline) {
                .notification(sighting: $0.sighting)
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
            deadline.poll { NotificationCenterUI.bannerShown(match) ? nil : true } == nil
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
        case .status, .presence, .watchPresence, .openApplication, .systemDialogs, .restoreAll, .quit:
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
            let presence = watch.map(PresenceObserver.watch)
            let frontmost = NSWorkspace.shared.frontmostApplication.map {
                RunningIdentity(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
            }
            return .acted(outcome: ActionOutcome(place: found.place, pressed: pressed, frontmost: frontmost, presence: presence))
        }
    }

    /// Restores every journaled setting, newest first; entries that could not be restored stay journaled.
    private func restoreAll(deadline: Deadline) -> DriverResult {
        let entries = journal.entries()
        guard !entries.isEmpty else {
            return .restored(entries: 0)
        }
        guard AccessibilityTrustCheck.current() == .granted else {
            return .accessibilityNotGranted(instruction: instruction)
        }
        let failed = entries.reversed().filter { entry in
            SettingsCommands.apply(entry, deadline: deadline).isFailure
        }
        do {
            try journal.replace(with: failed.reversed())
        } catch {
            return .failed(reason: "the journal cannot be rewritten: \(error)")
        }
        return failed.isEmpty
            ? .restored(entries: entries.count)
            : .failed(reason: "these settings could not be restored and stay journaled: \(failed)")
    }
}

/// Path text helpers of the driver.
extension String {
    /// The string without trailing copies of `suffix`.
    func trimmingSuffix(_ suffix: Character) -> String {
        String(reversed().drop { $0 == suffix }.reversed())
    }
}

/// How the driver classifies its own answers.
extension DriverResult {
    /// Whether the result says the command did not do what it was asked.
    var isFailure: Bool {
        switch self {
        case .accessibilityNotGranted, .notFound, .timedOut, .failed: true
        case .status, .notification, .acted, .bannerGone, .promptAnswered, .loginItem, .changed, .removal, .presence,
            .presenceSummary, .opened, .dialogs, .restored, .quitting:
            false
        }
    }
}

/// `openApplication`: LaunchServices opens a bundle, as Finder and the Dock do or as `open -n` does.
enum ApplicationOpener {
    /// Opens the bundle at `path` and waits for LaunchServices' answer.
    static func open(path: String, mode: OpenMode, deadline: Deadline) -> DriverResult {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = mode == .newInstance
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

    /// Their on-screen windows now.
    static func current() -> [DialogWindow] {
        WindowCensus.current().windows.filter { owners.contains($0.ownerName) }.map {
            DialogWindow(ownerName: $0.ownerName, pid: $0.pid, layer: $0.layer)
        }
    }
}
