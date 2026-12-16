internal import AppKit
internal import CoreGraphics
internal import FabricTestChannel
internal import Foundation

/// Where a bundle shows up for the user: Dock tiles, menu-bar ownership, status items, windows and app-switcher entries
/// (PN 0.3 W0-3, W0-8; PN-M1 to PN-M3).
///
/// Programmatic sources come first and need no grant: `ps` finds every process of the bundle's executable (also
/// launchd-spawned ones `NSRunningApplication` may not list), `NSRunningApplication` gives the activation policy (a
/// `.regular` process is what Cmd-Tab lists), `lsappinfo` gives LaunchServices' application type,
/// `CGWindowListCopyWindowInfo` counts on-screen windows and status-bar windows by owner pid, and `NSWorkspace` names
/// the menu-bar owner and the frontmost application. Only the Dock tiles need the Accessibility API (the Dock's
/// `AXDockItem` children carry the bundle URL); without the grant they are reported as not observable.
enum PresenceObserver {
    /// The presence of `target` now; the Dock walk stops at `deadline`.
    static func report(_ target: PresenceTarget, within deadline: Deadline) -> PresenceReport {
        let pids = processes(of: target)
        let windows = WindowCensus.current()
        return PresenceReport(
            processes: pids.map { pid in
                ProcessPresence(
                    pid: pid, policy: policy(of: pid), launchServicesType: launchServicesType(of: pid),
                    windows: windows.normalWindows(of: pid), statusItems: windows.statusItems(of: pid))
            },
            dockTiles: dockTiles(of: target, within: deadline),
            menuBarOwner: NSWorkspace.shared.menuBarOwningApplication.map(\.processIdentifier).flatMap { owner in
                pids.contains(owner) ? owner : nil
            },
            frontmost: NSWorkspace.shared.frontmostApplication.map {
                RunningIdentity(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
            })
    }

    /// Samples `watch.target` every 25 ms for `watch.milliseconds`, or until `deadline` if that comes first, and folds
    /// the samples into their maxima.
    ///
    /// `ps` runs once at the start (it takes about 100 ms, longer than an activator lives); each sample joins those
    /// pids that are still alive with the processes `NSRunningApplication` lists for the bundle, which is where every
    /// LaunchServices-launched instance, an activator included, appears at once. `lsappinfo` is left out of samples for
    /// the same reason.
    static func watch(_ watch: PresenceWatch, within deadline: Deadline) -> PresenceSummary {
        let end = deadline.capped(atMilliseconds: watch.milliseconds)
        let baseline = processes(of: watch.target)
        let samples = sequence(first: sample(watch.target, baseline: baseline, within: deadline)) { _ in
            guard !end.hasPassed else {
                return nil
            }
            Deadline.spin(for: .milliseconds(25))
            return sample(watch.target, baseline: baseline, within: deadline)
        }
        return samples.reduce(PresenceSummary.empty) { $0.adding($1) }
    }

    /// One cheap sample of `target`.
    private static func sample(_ target: PresenceTarget, baseline: [Int32], within deadline: Deadline) -> PresenceSample {
        let pids = Array(Set(baseline.filter { kill($0, 0) == 0 } + registeredProcesses(of: target))).sorted()
        let windows = WindowCensus.current()
        let owner = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier
        return PresenceSample(
            pids: pids,
            switcherEntries: pids.filter { policy(of: $0) == .regular }.count,
            dockTiles: dockTiles(of: target, within: deadline),
            windows: pids.map { windows.normalWindows(of: $0) }.reduce(0, +),
            menuBarOwner: owner.flatMap { pids.contains($0) ? $0 : nil },
            frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    /// The processes `NSRunningApplication` lists for the bundle identifier at the target's path, both paths compared
    /// with their symbolic links resolved (a worktree reaches the run folder through a link, LaunchServices reports the
    /// real path).
    private static func registeredProcesses(of target: PresenceTarget) -> [Int32] {
        let bundlePath = resolvedPath(of: URL(filePath: target.bundlePath, directoryHint: .isDirectory))
        return NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier)
            .filter { $0.bundleURL.map(resolvedPath(of:)) == bundlePath }
            .map(\.processIdentifier)
    }

    /// `url`'s path with symbolic links resolved and without a trailing slash.
    private static func resolvedPath(of url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
    }

    /// The pids of every process whose executable is the bundle's, from `ps`, joined with the processes
    /// `NSRunningApplication` lists for the bundle identifier at that path.
    static func processes(of target: PresenceTarget) -> [Int32] {
        let bundleURL = URL(filePath: target.bundlePath, directoryHint: .isDirectory).standardizedFileURL
        let executable = Bundle(url: bundleURL)?.executableURL?.resolvingSymlinksInPath().path(percentEncoded: false)
        let listed = executable.map(processesRunning) ?? []
        return Array(Set(listed + registeredProcesses(of: target))).sorted()
    }

    /// The pids whose command path is `executable` (`ps -axo pid=,comm=`). launchd starts a job's `BundleProgram` by
    /// its path inside the bundle, so the headless role's command is `Contents/MacOS/Fabric`, relative: a relative
    /// command that ends `executable` counts when `NSRunningApplication` names `executable` for that pid.
    private static func processesRunning(_ executable: String) -> [Int32] {
        guard let listing = ToolRunner.output(of: "/bin/ps", ["-axo", "pid=,comm="]) else {
            return []
        }
        return listing.split(separator: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else {
                return nil
            }
            let command = trimmed[space...].trimmingCharacters(in: .whitespaces)
            guard command.hasPrefix("/") else {
                let named = executable.hasSuffix("/\(command)")
                    && NSRunningApplication(processIdentifier: pid)?.executableURL.map(resolvedPath(of:)) == executable
                return named ? pid : nil
            }
            return URL(filePath: command).resolvingSymlinksInPath().path(percentEncoded: false) == executable ? pid : nil
        }
    }

    /// The activation policy of `pid`, or `unresolved`.
    static func policy(of pid: Int32) -> PolicyObservation {
        guard let application = NSRunningApplication(processIdentifier: pid) else {
            return .unresolved
        }
        return switch application.activationPolicy {
        case .regular: .regular
        case .accessory: .accessory
        case .prohibited: .prohibited
        @unknown default: .unresolved
        }
    }

    /// LaunchServices' application type of `pid` (the `type="…"` field of `lsappinfo info -only applicationtype`),
    /// absent when LaunchServices does not know it.
    private static func launchServicesType(of pid: Int32) -> String? {
        ToolRunner.output(of: "/usr/bin/lsappinfo", ["info", "-only", "applicationtype", "\(pid)"])
            .flatMap { $0.firstMatch(of: /type="([^"]+)"/) }
            .map { String($0.1) }
    }

    /// The Dock tiles of the bundle that show it running (a tile whose `AXIsApplicationRunning` is false, such as the
    /// "recent applications" tile a quit UI role leaves, is no presence), or why they cannot be read.
    static func dockTiles(of target: PresenceTarget, within deadline: Deadline) -> DockTileObservation {
        guard AccessibilityTrustCheck.current() == .granted else {
            return .notObservable(reason: "accessibilityNotGranted")
        }
        guard let dock = AXNode.application(bundleIdentifier: "com.apple.dock") else {
            return .notObservable(reason: "the Dock is not running")
        }
        let bundlePath = resolvedPath(of: URL(filePath: target.bundlePath, directoryHint: .isDirectory))
        let items = dock.descendants(maxDepth: 3, limit: 500, within: deadline).compactMap { node in
            node.subrole == "AXApplicationDockItem"
                ? DockItem(
                    filePath: node.filePath.map { resolvedPath(of: URL(filePath: $0, directoryHint: .isDirectory)) },
                    running: node.flag("AXIsApplicationRunning"))
                : nil
        }
        guard !deadline.hasPassed else {
            return .notObservable(reason: "the command's deadline passed while the Dock was read")
        }
        guard !items.isEmpty else {
            return .notObservable(reason: "the Dock lists no application items")
        }
        return .observed(count: items.filter { $0.filePath == bundlePath && $0.running != false }.count)
    }
}

/// An application item of the Dock, with the file path and running state read in the walk that found it.
private struct DockItem {
    /// The item's `AXURL` as a file path, when it has one.
    let filePath: String?
    /// `AXIsApplicationRunning`, when the item reports it: false for a kept or recently used application's tile that
    /// no running process owns.
    let running: Bool?
}

/// One presence sample, folded into a `PresenceSummary`.
struct PresenceSample {
    /// The bundle's pids.
    let pids: [Int32]
    /// How many of them are regular applications.
    let switcherEntries: Int
    /// The bundle's Dock tiles.
    let dockTiles: DockTileObservation
    /// Normal-layer windows of all its processes.
    let windows: Int
    /// The menu-bar owner, if it is one of `pids`.
    let menuBarOwner: Int32?
    /// The frontmost pid.
    let frontmost: Int32?
}

/// Folding samples into maxima.
extension PresenceSummary {
    /// The summary of no samples.
    static let empty = PresenceSummary(
        samples: 0, pidsSeen: [], maxProcesses: 0, maxSwitcherEntries: 0, maxDockTiles: .observed(count: 0),
        maxWindows: 0, menuBarOwners: [], frontmostPids: [])

    /// This summary with one more sample. Dock tiles stay not observable once any sample could not read them, so a
    /// maximum is never claimed over samples that were not all taken.
    func adding(_ sample: PresenceSample) -> PresenceSummary {
        let tiles: DockTileObservation = switch (maxDockTiles, sample.dockTiles) {
        case (.notObservable, _): maxDockTiles
        case (.observed, .notObservable): sample.dockTiles
        case (.observed(let current), .observed(let next)): .observed(count: max(current, next))
        }
        return PresenceSummary(
            samples: samples + 1,
            pidsSeen: Array(Set(pidsSeen + sample.pids)).sorted(),
            maxProcesses: max(maxProcesses, sample.pids.count),
            maxSwitcherEntries: max(maxSwitcherEntries, sample.switcherEntries),
            maxDockTiles: tiles,
            maxWindows: max(maxWindows, sample.windows),
            menuBarOwners: appendingNew(menuBarOwners, sample.menuBarOwner),
            frontmostPids: appendingNew(frontmostPids, sample.frontmost))
    }

    /// `list` with `value` appended when it is present and not yet listed.
    private func appendingNew(_ list: [Int32], _ value: Int32?) -> [Int32] {
        guard let value, !list.contains(value) else {
            return list
        }
        return list + [value]
    }
}

/// The on-screen windows of every process, by owner pid and layer, from `CGWindowListCopyWindowInfo` (owner pids and
/// layers need no Screen Recording grant).
struct WindowCensus {
    /// Each on-screen window's owner pid, owner name and layer.
    let windows: [WindowEntry]

    /// The windows on screen now.
    static func current() -> WindowCensus {
        let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return WindowCensus(
            windows: info.compactMap { entry in
                guard let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                    let layer = entry[kCGWindowLayer as String] as? Int,
                    let number = entry[kCGWindowNumber as String] as? Int
                else {
                    return nil
                }
                return WindowEntry(
                    number: number, pid: pid, ownerName: entry[kCGWindowOwnerName as String] as? String ?? "",
                    layer: layer)
            })
    }

    /// Normal-layer (0) windows of `pid`.
    func normalWindows(of pid: Int32) -> Int {
        windows.filter { $0.pid == pid && $0.layer == 0 }.count
    }

    /// Status-bar-layer (`kCGStatusWindowLevel`, 25) windows of `pid`: its menu-bar extras.
    func statusItems(of pid: Int32) -> Int {
        windows.filter { $0.pid == pid && $0.layer == 25 }.count
    }
}

/// One on-screen window.
struct WindowEntry {
    /// The window server's number of the window, unique while the window exists.
    let number: Int
    /// The owning process.
    let pid: Int32
    /// The owning process's name.
    let ownerName: String
    /// The window layer.
    let layer: Int
}
