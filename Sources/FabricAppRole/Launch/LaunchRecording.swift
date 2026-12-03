package import FabricCore
internal import FabricJSON
package import FabricPlatform
package import Foundation
internal import Synchronization
internal import os

/// A milestone of the app role's launch path and navigation (ES 1.9, PN 1.8.7), as the suite report and the tests see
/// it. The order is the point: the first frame comes before the runtime starts (C83), a destination is shown only from
/// the store, an activator ends without a window.
nonisolated package enum LaunchMilestone: Sendable, Equatable {
    /// This launch found `app.lock` held: it yielded to the running UI and exits with no window created.
    case activator(ActivatorOutcome)
    /// This process holds `app.lock`; the activation policy is `.regular`.
    case interface(pid: Int32)
    /// The window shell exists (`applicationWillFinishLaunching`).
    case windowShell
    /// The first display refresh with the room list populated (`launch.firstFrame`), at this uptime, with this many rows.
    case firstFrame(UptimeInstant, rooms: Int)
    /// The runtime started (ownership, sync, jobs), at this uptime.
    case runtimeStarted(UptimeInstant)
    /// The window navigated to a destination.
    case navigated(NavigationRecord)
    /// The timeline shows the row of the event a navigation asked for, read from the store.
    case eventShown(room: RoomId, event: EventId)
    /// A suite self-test ended.
    case selfTest(SelfTestOutcome)
    /// What Notification Center held for the bundle when a notification self-test read it.
    case delivered([DeliveredContentEntry])
    /// The bundle's notification permission when a permission self-test read it.
    case notificationPermission(NotificationPermissionReading)
    /// Sign-in created this account for this device.
    case signedIn(AccountKey, DeviceId)
    /// The call of a room moved to this phase.
    case callPhase(room: RoomId, phase: CallPhaseName)
    /// A call invite for the account arrived in this room and was not presented, because the account is not offered
    /// calls (ES 1.4.7: a guest on a server not known to advertise v1.2), so nothing could answer or decline it.
    case callNotOffered(room: RoomId)
    /// Sign-in opens this suite browser instead of the system browser session (`AppBrowser.loopback`), reported at launch
    /// so a runner presses no browser method in a bundle that would open the system session.
    case suiteBrowser(String)
    /// The main window's transcript of this room went from showing no message row to showing some, or back to none, at
    /// this uptime (a message, a picture or file, a poll, a removed message or one that cannot be read yet each count):
    /// how long a conversation takes to show its messages after it is opened, and whether shown messages vanish.
    case transcriptRows(room: RoomId, messages: Int, UptimeInstant)
    /// The picture laid over the conversation pane while it switched to this room lifted at this uptime, and the
    /// transcript then drew this many rows and its loading state or not: a pane with neither showed nothing.
    case paneShown(room: RoomId, rows: Int, loading: Bool, UptimeInstant)
}

/// What a navigation opened, as the suite report names it.
nonisolated package enum NavigationRecord: Sendable, Equatable {
    /// A room of an account at its live end.
    case room(AccountKey, RoomId)
    /// An event of a room, in its main timeline or a thread.
    case event(AccountKey, RoomId, EventId)
    /// A Settings pane.
    case settings(String)
    /// A user's profile of an account.
    case profile(AccountKey, UserId)
    /// The window as it was (no destination this build can open offline).
    case lastState
}

/// How a self-test ended.
nonisolated package enum SelfTestOutcome: Sendable, Equatable {
    /// The check passed.
    case passed
    /// The check failed for this reason.
    case failed(String)
}

/// `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`: the clock ES 1.10 measures cold launch on, read by the launcher before it
/// starts the app and by the app at its first frame, so the difference covers process start. `now()` reads it in
/// `SystemPerfReadings.swift`, the one clock adapter of the bench's readings.
nonisolated package struct UptimeInstant: Sendable, Hashable, Comparable {
    /// Nanoseconds of uptime, excluding sleep.
    package let nanoseconds: UInt64

    /// An instant from its nanoseconds.
    package init(nanoseconds: UInt64) {
        self.nanoseconds = nanoseconds
    }

    /// Orders by time.
    package static func < (lhs: UptimeInstant, rhs: UptimeInstant) -> Bool { lhs.nanoseconds < rhs.nanoseconds }
}

/// Where launch milestones go: the suite report file in a suite bundle, nowhere in production, a recorder in tests.
nonisolated package protocol LaunchRecording: Sendable {
    /// Records one milestone.
    func record(_ milestone: LaunchMilestone)
}

/// Production: milestones are only logged.
nonisolated package struct LoggedLaunchRecording: LaunchRecording {
    /// The recording.
    package init() {}

    /// Logs the milestone's kind (never an identifier, backbone 7.3).
    package func record(_ milestone: LaunchMilestone) {
        Log.launch.info("launch milestone: \(milestone.kind, privacy: .public)")
    }
}

/// The suite report of a suite bundle (`FABRIC_APP_REPORT`): one JSON object per line, appended as each milestone
/// happens, so a `gui` test reads what the real app did without attaching to it. It names rooms and events because it
/// exists only in bundles assembled for a test suite, on a scratch account.
nonisolated package final class SuiteReportFile: LaunchRecording {
    /// The file.
    private let url: URL
    /// Serialises appends.
    private let lock = Mutex(())

    /// A report appending to `url`, created empty if missing.
    package init(url: URL) {
        self.url = url
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            _ = FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data())
        }
    }

    /// Appends the milestone as one line.
    package func record(_ milestone: LaunchMilestone) {
        LoggedLaunchRecording().record(milestone)
        let line = Data(milestone.json.encoded() + [UInt8(ascii: "\n")])
        lock.withLock { _ in
            guard let handle = try? FileHandle(forWritingTo: url) else {
                Log.launch.error("the suite report could not be opened")
                return
            }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
                try handle.close()
            } catch {
                Log.launch.error("the suite report could not be written")
            }
        }
    }
}

nonisolated extension LaunchMilestone {
    /// The milestone's kind, the `event` member of its report line.
    package var kind: String {
        switch self {
        case .activator: "activator"
        case .interface: "interface"
        case .windowShell: "windowShell"
        case .firstFrame: "firstFrame"
        case .runtimeStarted: "runtimeStarted"
        case .navigated: "navigated"
        case .eventShown: "eventShown"
        case .selfTest: "selfTest"
        case .delivered: "delivered"
        case .notificationPermission: "notificationPermission"
        case .signedIn: "signedIn"
        case .callPhase: "callPhase"
        case .callNotOffered: "callNotOffered"
        case .suiteBrowser: "suiteBrowser"
        case .transcriptRows: "transcriptRows"
        case .paneShown: "paneShown"
        }
    }

    /// The report line's object.
    var json: JSONValue {
        var object = JSONObject()
        object["event"] = .string(kind)
        switch self {
        case .activator(let outcome):
            object["outcome"] = .string(Self.name(of: outcome))
            object["windows"] = .number(JSONNumber(Int64(0)))
        case .interface(let pid):
            object["pid"] = .number(JSONNumber(Int64(pid)))
        case .windowShell:
            break
        case .firstFrame(let instant, let rooms):
            object["uptimeNanoseconds"] = .string(String(instant.nanoseconds))
            object["rooms"] = .number(JSONNumber(Int64(rooms)))
        case .runtimeStarted(let instant):
            object["uptimeNanoseconds"] = .string(String(instant.nanoseconds))
        case .navigated(let record):
            object["destination"] = record.json
            object["uptimeNanoseconds"] = .string(String(UptimeInstant.now().nanoseconds))
        case .eventShown(let room, let event):
            object["room"] = .string(room.rawValue)
            object["eventId"] = .string(event.rawValue)
        case .selfTest(.passed):
            object["outcome"] = "passed"
        case .selfTest(.failed(let reason)):
            object["outcome"] = "failed"
            object["reason"] = .string(reason)
        case .delivered(let entries):
            object["notifications"] = .array(entries.map(\.json))
        case .notificationPermission(let reading):
            object["status"] = .string(reading.status)
            object["alerts"] = .string(reading.alerts)
            object["alertStyle"] = .string(reading.alertStyle)
            object["badge"] = .string(reading.badge)
        case .signedIn(let account, let device):
            object["account"] = .string(account.rawValue)
            object["deviceId"] = .string(device.rawValue)
        case .callPhase(let room, let phase):
            object["room"] = .string(room.rawValue)
            object["phase"] = .string(phase.rawValue)
        case .callNotOffered(let room):
            object["room"] = .string(room.rawValue)
        case .suiteBrowser(let browser):
            object["browser"] = .string(browser)
        case .transcriptRows(let room, let messages, let instant):
            object["room"] = .string(room.rawValue)
            object["messages"] = .number(JSONNumber(Int64(messages)))
            object["uptimeNanoseconds"] = .string(String(instant.nanoseconds))
        case .paneShown(let room, let rows, let loading, let instant):
            object["room"] = .string(room.rawValue)
            object["rows"] = .number(JSONNumber(Int64(rows)))
            object["loading"] = .bool(loading)
            object["uptimeNanoseconds"] = .string(String(instant.nanoseconds))
        }
        return .object(object)
    }

    /// The report name of an activator's outcome.
    private static func name(of outcome: ActivatorOutcome) -> String {
        switch outcome {
        case .handedOver: "handedOver"
        case .refused: "refused"
        case .signalledInBackground: "signalledInBackground"
        case .noInterface: "noInterface"
        }
    }
}

nonisolated extension NavigationRecord {
    /// The report object of a navigation.
    var json: JSONValue {
        var object = JSONObject()
        switch self {
        case .room(let account, let room):
            object["kind"] = "room"
            object["account"] = .string(account.rawValue)
            object["room"] = .string(room.rawValue)
        case .event(let account, let room, let event):
            object["kind"] = "event"
            object["account"] = .string(account.rawValue)
            object["room"] = .string(room.rawValue)
            object["eventId"] = .string(event.rawValue)
        case .settings(let pane):
            object["kind"] = "settings"
            object["pane"] = .string(pane)
        case .profile(let account, let user):
            object["kind"] = "profile"
            object["account"] = .string(account.rawValue)
            object["user"] = .string(user.rawValue)
        case .lastState:
            object["kind"] = "lastState"
        }
        return .object(object)
    }
}

/// A delivered notification as the suite report writes it.
nonisolated extension DeliveredContentEntry {
    /// The report object of one delivered notification.
    var json: JSONValue {
        var object = JSONObject()
        object["identifier"] = .string(identifier)
        object["category"] = .string(category)
        object["thread"] = .string(thread)
        object["title"] = .string(title)
        object["subtitle"] = .string(subtitle)
        object["body"] = .string(body)
        object["activation"] = .string(activation)
        object["deliveredMilliseconds"] = .number(JSONNumber(Int64((delivered * 1_000).rounded())))
        return .object(object)
    }
}
