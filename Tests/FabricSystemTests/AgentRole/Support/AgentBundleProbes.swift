import AppKit
import CoreGraphics
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricTestScratch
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

    /// Starts `app`'s executable with `argument` on a scratch data root, keychain run and home of its own (a test copy
    /// started without them refuses before it reads its role) and waits for it to end.
    static func run(
        _ app: URL, argument: String, keychainRun: String = "refusal-\(UUID().uuidString.prefix(8).lowercased())"
    ) throws -> RoleRefusal {
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/Fabric")
        process.arguments = argument.split(separator: " ").map(String.init)
        process.environment = ProcessInfo.processInfo.environment.merging([
            "FABRIC_DATA_ROOT": try TestScratch.newFolder(named: "refusal-root").path(percentEncoded: false),
            "FABRIC_KEYCHAIN_RUN": keychainRun,
            "CFFIXED_USER_HOME": try TestScratch.newFolder(named: "refusal-home").path(percentEncoded: false),
        ]) { _, own in own }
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
///
/// An empty answer counts only when the tool read the process: `heap` shows a hardened process that lacks
/// `get-task-allow` only as readonly memory, where no malloc object's class can be read, so a report that is not
/// one of a readable process fails instead of reading as "no app-only object" (CR-W12-88; the bundle variant runs on a
/// `--debuggable` gui bundle for that reason).
enum AppOnlyState {
    /// Class-name fragments no headless-role object may carry.
    static let classFragments = ["RTC", "AVPlayer", "AVAsset", "AVCapture", "AVAudio", "QLPreview", "NSHostingView", "SwiftUI.", "NSWindow", "NSView"]
    /// Thread-name fragments no headless-role thread may carry (lower case).
    static let threadFragments = ["webrtc", "coremedia", "avfoundation", "cvdisplaylink", "coreanimation.render", "com.apple.ca."]
    /// What `heap` prints, with the pid, when it may read only the readonly memory of a hardened process.
    static let notDebuggableNotice = "is not debuggable"

    /// The class names of `pid`'s heap objects that match a fragment (`heap`).
    static func heapObjects(of pid: Int32) throws -> [String] {
        try objects(inHeapReport: try ToolRun.run("/usr/bin/heap", [String(pid)]))
    }

    /// The class names of one `heap` report's rows (count, bytes, average, class name, and for an object its type and
    /// binary) that match a fragment. Fails when `heap` did not exit 0, printed the not-debuggable notice, or classified
    /// no object at all: a running agent always holds Objective-C and Swift objects, so a report with only `non-object`
    /// rows is one of a process whose objects `heap` could not read.
    static func objects(inHeapReport report: ToolRun.Outcome) throws(AppOnlyStateError) -> [String] {
        guard report.status == 0 else {
            throw .toolFailed(tool: "heap", status: report.status, standardError: report.standardError)
        }
        guard !(report.standardOutput + report.standardError).contains(notDebuggableNotice) else {
            throw .unreadable(tool: "heap")
        }
        let rows = report.standardOutput.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
            .filter { $0.count >= 4 && Int($0[0]) != nil }
        guard rows.contains(where: { $0.count >= 6 && $0[3] != "non-object" }) else {
            throw .noneRead(tool: "heap")
        }
        return rows.map { String($0[3]) }.filter { name in classFragments.contains { name.hasPrefix($0) || name.contains("." + $0) } }
    }

    /// The thread lines of a one-second `sample` of `pid` that name app-only work.
    static func threadNames(of pid: Int32) throws -> [String] {
        try threads(inSample: try ToolRun.run("/usr/bin/sample", [String(pid), "1", "-mayDie"]))
    }

    /// The thread lines of one `sample` report that name app-only work. Fails when `sample` did not exit 0 or listed no
    /// thread at all: every process has a main thread, so a report without one is one of a process `sample` could not
    /// read.
    static func threads(inSample report: ToolRun.Outcome) throws(AppOnlyStateError) -> [String] {
        guard report.status == 0 else {
            throw .toolFailed(tool: "sample", status: report.status, standardError: report.standardError)
        }
        let lines = report.standardOutput.split(separator: "\n").map(String.init).filter { $0.lowercased().contains("thread_") }
        guard !lines.isEmpty else {
            throw .noneRead(tool: "sample")
        }
        return lines.filter { line in threadFragments.contains { line.lowercased().contains($0) } }
    }
}

/// Why `AppOnlyState` could not tell whether an agent holds app-only state.
enum AppOnlyStateError: Error, Equatable, CustomStringConvertible {
    /// The tool exited with a status other than 0.
    case toolFailed(tool: String, status: Int32, standardError: String)
    /// The tool said it may not read the process's writable memory (a hardened process without `get-task-allow`).
    case unreadable(tool: String)
    /// The tool's report holds no object or thread of the process, so nothing in it was read.
    case noneRead(tool: String)

    /// The failure's text.
    var description: String {
        switch self {
        case .toolFailed(let tool, let status, let standardError): "\(tool) exited \(status): \(standardError)"
        case .unreadable(let tool): "\(tool) may not read the process (hardened without get-task-allow)"
        case .noneRead(let tool): "\(tool) read nothing of the process"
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
            await LaunchdJobExit.wait(for: pid)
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

/// The process probe of a newer copy: the production probe (`RunningProcessProbe`) for that copy's executable, which
/// reads a pid's executable and arguments from the kernel.
struct BundleProbe: HolderProbe {
    /// The copy.
    let app: URL

    /// What `pid` is.
    func identify(pid: Int32) async -> ProbedProcess {
        await RunningProcessProbe(executable: app.appending(path: "Contents/MacOS/Fabric")).identify(pid: pid)
    }

    /// Never called by the registrar.
    func terminate(pid: Int32) async {}
}

/// The end of a process the test did not start, awaited on the kernel's exit event (a dispatch process source) rather
/// than by polling: a job's agent that launchd stopped.
enum LaunchdJobExit {
    /// Returns once `pid` has exited; at once when it already has.
    static func wait(for pid: Int32) async {
        let (exits, ended) = AsyncStream<Void>.makeStream()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        source.setEventHandler { ended.finish() }
        source.resume()
        if kill(pid, 0) != 0 {
            ended.finish()
        }
        for await _ in exits {}
        source.cancel()
    }
}
