import FabricCore
import FabricTestChannel
import Foundation

/// The suite's handle on `FabricTestDriver` (PN 4.2): the signed `build/Fabric Test Driver.app`, started through
/// LaunchServices so it is its own responsible process for its Accessibility grant, and reached over the JSON-lines
/// files of one channel folder (`requests.jsonl`, `responses.jsonl`).
///
/// `scripts/test.sh platform` assembles the bundle, starts one driver for the run and exports its folder as
/// `FABRIC_TEST_DRIVER_CHANNEL`; a check run outside the script starts its own driver in the run folder, and
/// `TestDriverChecks` always starts a private one (`launch`), so its requests never interleave with the platform
/// checks'. Calls block while they poll the response file, like `ScratchBundle.tearDown()`, so a suite's `deinit` can
/// restore settings. An `accessibilityNotGranted` answer becomes `PlatformCheckError.accessibilityNotGranted` carrying
/// the owner's one-time step, so a check without the grant fails with that step instead of timing out.
struct TestDriver {
    /// The channel folder.
    let channel: URL
    /// The driver's start-up status.
    let status: DriverStatus

    /// The bundle `scripts/bundle-test-driver.sh` assembles.
    static let bundle = Repository.root.appending(path: "build/Fabric Test Driver.app", directoryHint: .isDirectory)

    /// The request file.
    var requests: URL { channel.appending(path: "requests.jsonl") }
    /// The response file.
    var responses: URL { channel.appending(path: "responses.jsonl") }

    /// The run's driver: the one `scripts/test.sh` started if it is still alive, else a new one in the run folder.
    static func connect() throws(PlatformCheckError) -> TestDriver {
        if let exported = ProcessInfo.processInfo.environment["FABRIC_TEST_DRIVER_CHANNEL"],
            let running = try? attach(URL(filePath: exported, directoryHint: .isDirectory))
        {
            return running
        }
        let channel = try Repository.runFolder(named: "driver")
        if let running = try? attach(channel) {
            return running
        }
        return try launch(channel)
    }

    /// Starts a driver on `channel` through LaunchServices (`open -g -n`) and waits for its `hello`. The run's
    /// window-screen request and signpost switch are passed on, so the apps the driver opens get them too.
    static func launch(_ channel: URL) throws(PlatformCheckError) -> TestDriver {
        guard FileManager.default.fileExists(atPath: bundle.appending(path: "Contents/Info.plist").path(percentEncoded: false)) else {
            throw .processFailed("no test driver at \(bundle.path(percentEncoded: false)); run scripts/bundle-test-driver.sh")
        }
        do {
            try FileManager.default.createDirectory(at: channel, withIntermediateDirectories: true)
        } catch {
            throw .fileFailed("cannot create the driver channel \(channel.path(percentEncoded: false)): \(error)")
        }
        let earlier = (try? helloLines(in: channel).count) ?? 0
        try Processes.tool(
            "/usr/bin/open",
            ["-g", "-n"] + LaunchForwarding.openArguments()
                + [bundle.path(percentEncoded: false), "--args", "--channel", channel.path(percentEncoded: false)])
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if let hello = try helloLines(in: channel).dropFirst(earlier).last {
                return TestDriver(channel: channel, status: hello)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw .timedOut("the test driver's hello in \(channel.path(percentEncoded: false))")
    }

    /// The driver whose latest `hello` in `channel` names a live process.
    private static func attach(_ channel: URL) throws(PlatformCheckError) -> TestDriver {
        guard let hello = try helloLines(in: channel).last, Processes.isAlive(hello.pid) else {
            throw .processFailed("no live test driver on \(channel.path(percentEncoded: false))")
        }
        return TestDriver(channel: channel, status: hello)
    }

    /// The status reports of every `hello` line in `channel`'s response file.
    private static func helloLines(in channel: URL) throws(PlatformCheckError) -> [DriverStatus] {
        try responses(in: channel.appending(path: "responses.jsonl")).compactMap { response in
            guard response.id == "hello", case .status(let report) = response.result else {
                return nil
            }
            return report
        }
    }

    /// Every decodable response line of `file`; a missing file has none.
    static func responses(in file: URL) throws(PlatformCheckError) -> [DriverResponse] {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return []
        }
        do {
            return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { line in
                try? JSONDecoder().decode(DriverResponse.self, from: Data(line.utf8))
            }
        } catch {
            throw .fileFailed("cannot read \(file.path(percentEncoded: false)): \(error)")
        }
    }

    /// Sends `command` and waits for its answer: the driver gets `timeout`, the suite waits 15 s longer, and a driver
    /// that exits meanwhile fails the call at once.
    func send(_ command: DriverCommand, timeout: Duration = .seconds(30)) throws(PlatformCheckError) -> DriverResult {
        let request = DriverRequest(
            id: UUID().uuidString, timeoutMilliseconds: Int(timeout.components.seconds * 1000), command: command)
        let line: Data
        do {
            line = try JSONEncoder().encode(request)
        } catch {
            throw .fileFailed("cannot encode the driver request: \(error)")
        }
        return try exchange(line, id: request.id, waiting: timeout + .seconds(15), for: "\(command)")
    }

    /// Writes one raw request line and waits for the answer carrying `id`; the channel checks use it to send lines the
    /// driver must refuse.
    func exchange(_ line: Data, id: String, waiting: Duration, for what: String) throws(PlatformCheckError) -> DriverResult {
        do {
            let handle = try FileHandle(forWritingTo: requests)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line + Data("\n".utf8))
        } catch {
            throw .fileFailed("cannot write the driver request: \(error)")
        }
        let deadline = ContinuousClock.now + waiting
        while ContinuousClock.now < deadline {
            if let answer = try Self.responses(in: responses).last(where: { $0.id == id }) {
                return answer.result
            }
            guard Processes.isAlive(status.pid) else {
                throw .processFailed("the test driver (pid \(status.pid)) exited while performing \(what)")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw .timedOut("the test driver's answer to \(what)")
    }

    /// Sends `command` and extracts the payload the check needs; `accessibilityNotGranted` and any other answer are
    /// thrown.
    func perform<Payload>(
        _ command: DriverCommand, timeout: Duration = .seconds(30), _ extract: (DriverResult) -> Payload?
    ) throws(PlatformCheckError) -> Payload {
        let result = try send(command, timeout: timeout)
        if case .accessibilityNotGranted(let instruction) = result {
            throw .accessibilityNotGranted(instruction)
        }
        guard let payload = extract(result) else {
            throw .driverFailed("\(command) answered \(result)")
        }
        return payload
    }

    /// Clicks, presses an action on or replies to a notification.
    func act(_ command: DriverCommand, timeout: Duration = .seconds(40)) throws(PlatformCheckError) -> ActionOutcome {
        try perform(command, timeout: timeout) { result in
            guard case .acted(let outcome) = result else {
                return nil
            }
            return outcome
        }
    }

    /// Whether a notification shows up within `timeout`: `notFound` is an observation here, not a failure.
    func sighting(
        _ match: NotificationMatch, scope: NotificationScope, timeout: Duration
    ) throws(PlatformCheckError) -> Sighting {
        try perform(.findNotification(match: match, scope: scope), timeout: timeout) { result in
            switch result {
            case .notification(let sighting): .seen(sighting)
            case .notFound: .notSeen
            default: nil
            }
        }
    }

    /// Waits for a banner to go; reports whether it went before `timeout`.
    func bannerDisappearance(_ match: NotificationMatch, timeout: Duration) throws(PlatformCheckError) -> Disappearance {
        try perform(.awaitBannerGone(match: match), timeout: timeout) { result in
            switch result {
            case .bannerGone: .disappeared
            case .timedOut: .stillShown
            default: nil
            }
        }
    }

    /// Answers the permission prompt of `appName`; reports whether a prompt appeared within `timeout`.
    func answerPermissionPrompt(
        appName: String, answer: PermissionAnswer, timeout: Duration
    ) throws(PlatformCheckError) -> PromptSighting {
        try perform(.answerPermissionPrompt(appName: appName, answer: answer), timeout: timeout) { result in
            switch result {
            case .promptAnswered(let outcome): .answered(outcome)
            case .notFound: .noPrompt
            default: nil
            }
        }
    }

    /// Reads a Login Items row.
    func readLoginItem(names: [String]) throws(PlatformCheckError) -> LoginItemObservation {
        try perform(.readLoginItem(names: names), timeout: .seconds(40)) { result in
            guard case .loginItem(let observation) = result else {
                return nil
            }
            return observation
        }
    }

    /// Switches a Login Items row.
    func setLoginItem(names: [String], to state: SwitchState) throws(PlatformCheckError) -> LoginItemObservation {
        try perform(.setLoginItem(names: names, state: state), timeout: .seconds(40)) { result in
            guard case .loginItem(let observation) = result else {
                return nil
            }
            return observation
        }
    }

    /// Changes a notification setting or Do Not Disturb.
    func change(_ command: DriverCommand) throws(PlatformCheckError) -> SettingChange {
        try perform(command, timeout: .seconds(40)) { result in
            guard case .changed(let change) = result else {
                return nil
            }
            return change
        }
    }

    /// The Focus Control Center shows.
    func readFocus() throws(PlatformCheckError) -> FocusObservation {
        try perform(.readFocus) { result in
            guard case .focus(let observation) = result else {
                return nil
            }
            return observation
        }
    }

    /// Removes an application's notification settings if macOS offers it.
    func removeNotificationSettings(of app: AppReference) throws(PlatformCheckError) -> RemovalOutcome {
        try perform(.removeNotificationSettings(app: app), timeout: .seconds(40)) { result in
            guard case .removal(let outcome) = result else {
                return nil
            }
            return outcome
        }
    }

    /// The presence of `target` now.
    func presence(of target: PresenceTarget) throws(PlatformCheckError) -> PresenceReport {
        try perform(.presence(target: target)) { result in
            guard case .presence(let report) = result else {
                return nil
            }
            return report
        }
    }

    /// The presence maxima of `target` over `duration`.
    func watchPresence(of target: PresenceTarget, for duration: Duration) throws(PlatformCheckError) -> PresenceSummary {
        let milliseconds = Int(duration.components.seconds * 1000)
        return try perform(.watchPresence(watch: PresenceWatch(target: target, milliseconds: milliseconds))) { result in
            guard case .presenceSummary(let summary) = result else {
                return nil
            }
            return summary
        }
    }

    /// Opens a bundle through LaunchServices.
    func open(_ path: String, mode: OpenMode) throws(PlatformCheckError) -> Int32 {
        try perform(.openApplication(path: path, mode: mode)) { result in
            guard case .opened(let pid) = result else {
                return nil
            }
            return pid
        }
    }

    /// The Keychain and authentication dialogs on screen.
    func systemDialogs() throws(PlatformCheckError) -> [DialogWindow] {
        try perform(.systemDialogs) { result in
            guard case .dialogs(let windows) = result else {
                return nil
            }
            return windows
        }
    }

    /// The driver's status now.
    func currentStatus() throws(PlatformCheckError) -> DriverStatus {
        try perform(.status) { result in
            guard case .status(let report) = result else {
                return nil
            }
            return report
        }
    }

    /// What the driver's settings journal holds now.
    func journal() throws(PlatformCheckError) -> JournalContents {
        try currentStatus().journal
    }

    /// Restores every journaled setting and reports what happened to each; settings that stay changed are in the
    /// report's `remaining`, which the caller must check.
    func restoreAll() throws(PlatformCheckError) -> RestoreReport {
        try perform(.restoreAll, timeout: .seconds(120)) { result in
            guard case .restored(let report) = result else {
                return nil
            }
            return report
        }
    }
}

/// Whether a notification was seen.
enum Sighting: Equatable, Encodable {
    /// It was, and this is what the driver read.
    case seen(NotificationSighting)
    /// It did not appear in time.
    case notSeen
}

/// Whether a banner went away.
enum Disappearance: String, Equatable, Encodable {
    /// It went.
    case disappeared
    /// It was still shown at the deadline.
    case stillShown
}

/// Whether a permission prompt appeared and was answered.
enum PromptSighting: Equatable, Encodable {
    /// It appeared and was answered.
    case answered(PromptOutcome)
    /// None appeared in time.
    case noPrompt
}
