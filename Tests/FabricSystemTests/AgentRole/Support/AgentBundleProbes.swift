import AppKit
import CoreGraphics
import FabricCore
import FabricRuntime
import Foundation
import Synchronization

/// The windows a process owns, from the window server's list.
enum AgentWindows {
    /// How many windows `pid` owns, on screen or not.
    static func count(of pid: Int32) -> Int {
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.count
    }
}

/// One start of the bundle's executable with a malformed role argument (backbone 1.4.1, BB-A28).
struct RoleRefusal: Sendable {
    /// The exit status.
    let status: Int32
    /// `fault` entries the process logged.
    let faults: Int
    /// Windows it owned while it ran.
    let windows: Int

    /// Starts `app`'s executable with `argument` and waits for it to end.
    static func run(_ app: URL, argument: String) throws -> RoleRefusal {
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/Fabric")
        process.arguments = argument.split(separator: " ").map(String.init)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let windows = AgentWindows.count(of: process.processIdentifier)
        process.waitUntilExit()
        let log = try ToolRun.run(
            "/usr/bin/log",
            ["show", "--last", "2m", "--style", "ndjson", "--predicate", "processID == \(process.processIdentifier) AND messageType == fault"])
        let faults = log.standardOutput.split(separator: "\n").filter { $0.contains("\"messageType\"") }.count
        return RoleRefusal(status: process.terminationStatus, faults: faults, windows: windows)
    }
}

/// Signs of app-only code in a running agent: heap objects of UI, media and WebRTC classes, and thread names of those
/// frameworks (BB-A28).
enum AppOnlyState {
    /// Class-name fragments no headless-role object may carry.
    static let classFragments = ["RTC", "AVPlayer", "AVAsset", "AVCapture", "AVAudio", "QLPreview", "NSHostingView", "SwiftUI.", "NSWindow", "NSView"]
    /// Thread-name fragments no headless-role thread may carry (lower case).
    static let threadFragments = ["webrtc", "coremedia", "avfoundation", "cvdisplaylink", "coreanimation.render", "com.apple.ca."]

    /// The class names of `pid`'s heap objects that match a fragment (`heap`).
    static func heapObjects(of pid: Int32) throws -> [String] {
        let report = try ToolRun.run("/usr/bin/heap", [String(pid)])
        return report.standardOutput.split(separator: "\n").compactMap { line in
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            guard columns.count >= 4, Int(columns[0]) != nil else {
                return nil
            }
            let name = String(columns[3])
            return classFragments.contains { name.hasPrefix($0) || name.contains("." + $0) } ? name : nil
        }
    }

    /// The thread lines of a one-second `sample` of `pid` that name app-only work.
    static func threadNames(of pid: Int32) throws -> [String] {
        let report = try ToolRun.run("/usr/bin/sample", [String(pid), "1", "-mayDie"])
        return report.standardOutput.split(separator: "\n").map(String.init).filter { line in
            let lowered = line.lowercased()
            return lowered.contains("thread_") && threadFragments.contains { lowered.contains($0) }
        }
    }
}

/// launchd's view of a job.
enum LaunchdJobs {
    /// The `last exit code` `launchctl print` reports for `job`.
    static func lastExitCode(_ job: AgentJob) throws -> Int32? {
        let outcome = try ToolRun.run("/bin/launchctl", ["print", "gui/\(getuid())/\(job.label)"])
        for line in outcome.standardOutput.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("last exit code = ") {
                return Int32(trimmed.dropFirst("last exit code = ".count).prefix { $0.isNumber || $0 == "-" })
            }
        }
        return nil
    }
}

/// The background item over two launchd jobs, as a newer copy's registrar sees the channel's one job: `unregister()`
/// removes whichever job is loaded, `register()` loads the replacement.
final class LaunchctlRegistration: AgentRegistration {
    /// The old copy's job.
    private let current: AgentJob
    /// The newer copy's job.
    private let replacement: AgentJob
    /// Which job is loaded.
    private let loaded = Mutex(LoadedJob.current)
    /// The calls, by name.
    private let log = Mutex<[String]>([])

    /// The item with `current` loaded.
    init(current: AgentJob, replacement: AgentJob) {
        self.current = current
        self.replacement = replacement
    }

    /// The calls so far.
    var calls: [String] {
        log.withLock { $0 }
    }

    /// `enabled` while a job is loaded.
    func status() async -> AgentRegistrationStatus {
        switch loaded.withLock({ $0 }) {
        case .current, .replacement: .enabled
        case .none: .notRegistered
        }
    }

    /// Loads the replacement.
    func register() async throws(AgentRegistrationError) {
        log.withLock { $0.append("register") }
        do {
            try replacement.start()
        } catch {
            throw .failed(code: 1)
        }
        loaded.withLock { $0 = .replacement }
    }

    /// Removes the loaded job and waits until its agent is gone.
    func unregister() async throws(AgentRegistrationError) {
        log.withLock { $0.append("unregister") }
        let job: AgentJob? =
            switch loaded.withLock({ $0 }) {
            case .current: current
            case .replacement: replacement
            case .none: nil
            }
        let pid = try? job?.pid()
        job?.stop()
        if let pid {
            while kill(pid, 0) == 0 {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        loaded.withLock { $0 = .none }
    }

    /// Nothing to open.
    func openLoginItemsSettings() async {}
}

/// Which job of `LaunchctlRegistration` is loaded.
private enum LoadedJob: Sendable {
    /// The old copy's.
    case current
    /// The newer copy's.
    case replacement
    /// None.
    case none
}

/// The process probe of a newer copy: a pid is its headless role when `NSRunningApplication` resolves it to that copy's
/// executable with policy `.prohibited` (F-PN27).
struct BundleProbe: HolderProbe {
    /// The copy.
    let app: URL

    /// What `pid` is.
    func identify(pid: Int32) async -> ProbedProcess {
        guard let application = NSRunningApplication(processIdentifier: pid) else {
            return kill(pid, 0) == 0 ? .unconfirmed : .notRunning
        }
        let expected = app.appending(path: "Contents/MacOS/Fabric").resolvingSymlinksInPath().path(percentEncoded: false)
        guard application.executableURL?.resolvingSymlinksInPath().path(percentEncoded: false) == expected else {
            return .unconfirmed
        }
        return application.activationPolicy == .prohibited ? .headlessRole : .uiRole
    }

    /// Never called by the registrar.
    func terminate(pid: Int32) async {}
}
