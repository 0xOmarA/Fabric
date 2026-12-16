package import AppKit
package import FabricCore
package import FabricJSON
package import FabricPresentation
internal import FabricStore
internal import FabricSync
package import FabricUI
internal import FabricWork
package import Foundation
internal import os

/// Drives the window of a bench bundle through one `app.*` scenario after the first frame (ES 1.10, ES-S4) and returns
/// its result: the window is driven in code as the user would drive it (rooms opened as a click opens them, the
/// timeline's clip view moved each refresh, keys typed through `NSTextInputClient`, Return pressed through the text
/// view's command), every time is read from `readings` (`CLOCK_UPTIME_RAW` in a bench bundle), frame times and
/// per-refresh work come from the display link (`FrameMeter`), the scroll runs move by the meter's refresh dates (its
/// pace), CPU time comes from `readings` (the kernel's process clock), the footprint from the process's own
/// `proc_pid_rusage` reading (`FootprintReader`, no tool inspects the app from outside), and every pause and the typing
/// run's load sleep on the continuous clock of `time`, whose activity counts the driver's tasks (backbone 3.7).
///
/// So an in-process test drives a scenario with hand-driven frames, a fixed refresh pace, scripted readings and a manual
/// clock, and its sample counts never depend on how fast the machine is.
///
/// Each scenario needs the seeded root its launcher writes (`SeededAppRoot` in the `gui` suite): the rooms it switches
/// among, a room of 10,000 messages to scroll, a room of 10,000 members to type in beside a second room for the load,
/// a room of photos and voice messages whose thumbnails are in the account's media cache, and a room whose newest
/// messages root threads; `app.firstSyncLargeAccount` instead starts on a root with no account and the sign-in of a
/// seeded account on a server of its own (`FirstSyncSignIn`).
///
/// ```swift
/// let result = await PerfScenarioDriver(window: window, meter: meter, time: time, readings: SystemPerfReadings()).run(.roomSwitchWarm)
/// ```
package final class PerfScenarioDriver {
    /// A single history across app.memory and app.mediaScroll in this process.
    private static let memory = FootprintReader()
    /// The speed the timeline scrolls at, in points per second.
    static let scrollSpeed = 2_400.0
    /// The interval of keystrokes: 30 a second.
    static let keyInterval = Duration.milliseconds(33)
    /// The interval of the sends recorded in the other room while typing: 50 a second.
    static let loadInterval = Duration.milliseconds(20)
    /// The speed the media room scrolls at, in points per second: a flick through thousands of rows, so a run of a few
    /// thousand photos and voice messages takes about the scroll run's time each way.
    static let mediaScrollSpeed = 20_000.0

    /// How many samples each scenario takes and how long it waits.
    private let pacing: PerfScenarioPacing
    /// Whether windows go on screen (the occluded and minimised phases of `app.idleCPU` need them there).
    private let presentation: SurfacePresentation
    /// Whether the owner is at the Mac, so `app.idleCPU` may take the focus on screen.
    private let attendance: PerfAttendance
    /// The window driven.
    private let window: MainWindowController
    /// The display link's timings.
    private let meter: FrameMeter
    /// The clock the driver waits on.
    private let clock: OpenedClock
    /// The activity the driver's typing load runs in.
    private let activity: Activity
    /// The instants and CPU times the samples are measured with.
    private let readings: any PerfReadings
    /// A driver of `window` timing refreshes with `meter`, waiting on the continuous clock of `time`, measuring with
    /// `readings`, taking samples and pausing as `pacing` says, with the owner at the Mac as `attendance` says.
    package init(
        window: MainWindowController, meter: FrameMeter, time: TimeSource, readings: any PerfReadings, pacing: PerfScenarioPacing = .bench,
        attendance: PerfAttendance = .unattended
    ) {
        self.window = window
        self.meter = meter
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
        self.readings = readings
        self.pacing = pacing
        self.attendance = attendance
        presentation = window.parts.presentation
    }

    /// Runs `name` and returns its result's members; `app.firstSyncLargeAccount` signs in through `signIn`, the sign-in
    /// form the window shows, with what `root` gives (`FirstSyncSignIn`).
    package func run(_ name: PerfScenarioName, signIn: SignInModel? = nil, root: URL? = nil) async -> [String: JSONValue] {
        if name == .firstSyncLargeAccount {
            return await firstSync(through: signIn, as: root.flatMap(FirstSyncSignIn.read(in:)))
        }
        guard let session = window.session else {
            return ["error": "no account is shown"]
        }
        let rooms = session.list.displayed.map(\.id)
        switch name {
        case .coldLaunch:
            return ["error": "app.coldLaunch ends at the first frame"]
        case .roomSwitchWarm:
            return await switchRooms(Array(rooms.prefix(5)), in: session, warmUp: true)
        case .roomSwitchCold:
            return await switchRooms(rooms, in: session, warmUp: false)
        case .scroll10k:
            return await scroll(rooms.first, in: session)
        case .typing:
            return await type(in: rooms.first, loading: rooms.dropFirst().first, session: session)
        case .sendEcho:
            return await sendEchoes(in: rooms.first, session: session)
        case .idleCPU:
            return await idle(showing: rooms.first, session: session)
        case .memory:
            return await footprint(showing: rooms.first, session: session)
        case .mediaScroll:
            return await scrollMedia(rooms.first, in: session)
        case .threadOpen:
            return await openThreads(in: rooms.first, session: session)
        case .firstSyncLargeAccount:
            return ["error": "app.firstSyncLargeAccount starts at the sign-in form"]
        }
    }

    /// The rooms of ES-B18's first page: the room list's first page.
    static let firstRooms = 60

    /// ES-B18: the first sign-in to a large account in the window. The sign-in form, shown on a root with no account, is
    /// given the server, user and password of `credentials` as the user types them; from the refresh at which the server
    /// has issued the token (the form creates the account) the scenario times the refresh that shows the room list's
    /// first 60 rooms, and the store's `initialized` (the skeleton's final segment), read at each commit of the account's
    /// change feed.
    private func firstSync(through form: SignInModel?, as credentials: FirstSyncSignIn?) async -> [String: JSONValue] {
        guard window.session == nil, let form else {
            return ["error": "app.firstSyncLargeAccount starts on a root with no account, at the sign-in form"]
        }
        guard let credentials else {
            return ["error": "the root holds no sign-in for app.firstSyncLargeAccount"]
        }
        form.submitServer(credentials.server)
        _ = await RowWatch(scheduler: window.scheduler, readings: readings) { Self.serverAnswered(form.state) }.wait()
        if case .confirmingServer = form.state {
            form.useServerAnyway()
            _ = await RowWatch(scheduler: window.scheduler, readings: readings) { Self.serverAnswered(form.state) }.wait()
        }
        guard case .choosing = form.state else {
            return ["error": .string("the server was not usable: \(form.state)")]
        }
        form.signIn(user: credentials.user, password: credentials.password)
        let token = await RowWatch(scheduler: window.scheduler, readings: readings) { [window] in
            window.session != nil || Self.tokenIssued(form.state) || Self.signInStopped(form.state)
        }.wait()
        if Self.signInStopped(form.state), window.session == nil {
            return ["error": .string("the sign-in stopped: \(form.state)")]
        }
        _ = await RowWatch(scheduler: window.scheduler, readings: readings) { [window] in window.session != nil }.wait()
        guard let session = window.session else {
            return ["error": "no account is shown after the sign-in"]
        }
        let readers = session.surface.readers
        let commits = session.surface.feed.subscribeToEveryCommit()
        let readings = readings
        let timed = await withTrackedTaskGroup(in: activity, of: UptimeInstant?.self, returning: FirstSyncTimes.self) { group in
            group.addTask("perfScenario.initialized") { await Self.initialized(readers: readers, commits: commits, readings: readings) }
            var shown = 0
            let rooms = await RowWatch(scheduler: window.scheduler, readings: readings) { [list = session.list] in
                shown = list.displayed.count
                return shown >= Self.firstRooms
            }.wait()
            let initialized = await group.next() ?? nil
            return FirstSyncTimes(rooms: rooms, shown: shown, initialized: initialized)
        }
        guard let initialized = timed.initialized else {
            return ["error": "the store never became initialized"]
        }
        return [
            "tokenUptimeNanoseconds": .string(String(token.nanoseconds)), "roomsShown": .number(JSONNumber(Int64(timed.shown))),
            "firstRoomsNanoseconds": .string(String(timed.rooms.nanoseconds &- token.nanoseconds)),
            "initializedNanoseconds": .string(String(initialized.nanoseconds &- min(token.nanoseconds, initialized.nanoseconds))),
        ]
    }

    /// Whether discovery of the server has ended: its methods are shown, it asks to confirm the server, or it refused it.
    private static func serverAnswered(_ state: SignInState) -> Bool {
        switch state {
        case .choosing, .confirmingServer, .askingServer(.some): true
        case .askingServer(.none), .discovering, .working, .showingDeviceGrant, .registrationRequested, .signedIn: false
        }
    }

    /// Whether the server has issued the token: the form creates the account, or has created it.
    private static func tokenIssued(_ state: SignInState) -> Bool {
        switch state {
        case .working(_, .creatingAccount), .signedIn: true
        case .askingServer, .discovering, .confirmingServer, .choosing, .working, .showingDeviceGrant, .registrationRequested: false
        }
    }

    /// Whether the sign-in stopped without an account: refused, or back at the server field.
    private static func signInStopped(_ state: SignInState) -> Bool {
        switch state {
        case .choosing(_, .some), .askingServer(.some): true
        case .askingServer(.none), .discovering, .confirmingServer, .choosing(_, .none), .working, .showingDeviceGrant, .registrationRequested, .signedIn:
            false
        }
    }

    /// The instant the account store is first read as `initialized`: read now and again after each commit `commits`
    /// wakes for; nil when the feed ends first or the store cannot be read.
    nonisolated private static func initialized(readers: ReaderPool, commits: ChangeSubscription, readings: any PerfReadings) async -> UptimeInstant? {
        if await isInitialized(readers) {
            return readings.uptime()
        }
        for await _ in commits.wakeups {
            _ = commits.drain()
            if await isInitialized(readers) {
                return readings.uptime()
            }
        }
        return nil
    }

    /// Whether `readers` read the store as `initialized`.
    nonisolated private static func isInitialized(_ readers: ReaderPool) async -> Bool {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().lifecycle == .initialized }.value
        } catch {
            Log.launch.error("the store's lifecycle could not be read: \(cases: error)")
            return false
        }
    }

    // MARK: Scenarios

    /// ES-B2 and ES-B3: each switch's time from opening a room to the refresh that shows its rows. A warm run first
    /// shows every room once and then cycles through them; a cold run opens each room once.
    private func switchRooms(_ rooms: [RoomId], in session: AccountSession, warmUp: Bool) async -> [String: JSONValue] {
        guard rooms.count >= 2 else {
            return ["error": "the seeded root has fewer than two rooms"]
        }
        if warmUp {
            for room in rooms {
                _ = await open(room, in: session)
            }
        }
        var samples: [UInt64] = []
        let order = warmUp ? Array(Array(repeating: rooms, count: pacing.samples).joined().prefix(pacing.samples)) : rooms
        for room in order {
            samples.append(await open(room, in: session))
            await pause(pacing.gap)
        }
        return Self.summary(samples, named: "switch")
    }

    /// ES-B4: the display link's intervals and each refresh's work while the timeline scrolls towards older messages at
    /// a fixed speed.
    private func scroll(_ room: RoomId?, in session: AccountSession) async -> [String: JSONValue] {
        guard let room else {
            return ["error": "the seeded root has no room"]
        }
        _ = await open(room, in: session)
        await pause(pacing.settle)
        guard let scrollView = window.timeline.table.enclosingScrollView else {
            return ["error": "the timeline has no scroll view"]
        }
        meter.reset()
        meter.recording = true
        await ScrollRun(scheduler: window.scheduler, meter: meter, scrollView: scrollView, speed: Self.scrollSpeed, duration: pacing.run).run()
        meter.recording = false
        let samples = meter.samples
        var result = Self.summary(samples.intervals, named: "interval")
        result.merge(Self.summary(samples.map(\.nanoseconds), named: "work")) { first, _ in first }
        result["framesOver16ms"] = .number(JSONNumber(Int64(samples.intervals.filter { $0 > 16_700_000 }.count)))
        return result
    }

    /// ES-B5: each keystroke's main-thread time at 30 keys per second, while 50 sends per second are recorded in another
    /// room (store commits and list updates the window applies meanwhile).
    private func type(in room: RoomId?, loading other: RoomId?, session: AccountSession) async -> [String: JSONValue] {
        guard let room, let other else {
            return ["error": "the seeded root needs a room to type in and another for the load"]
        }
        _ = await open(room, in: session)
        guard let composer = window.pane.composer else {
            return ["error": "the room shows no composer"]
        }
        window.window?.makeFirstResponder(composer.textView)
        let sends = session.surface.sends
        let clock = clock
        let keys = pacing.samples &* 10
        let typed = await withTrackedTaskGroup(in: activity, of: Void.self, returning: TypedKeys.self) { group in
            group.addTask("perfScenario.sendLoad") { await Self.sendLoad(into: other, sends: sends, clock: clock) }
            let typed = await typeKeys(keys, into: composer)
            group.cancelAll()
            return typed
        }
        let samples = meter.samples
        let ends = Array(typed.starts.dropFirst()) + [readings.uptime()]
        let keystrokes = zip(zip(typed.starts, ends), typed.insertions).map { span, insertion in
            insertion &+ samples.work(from: span.0, to: span.1)
        }
        return Self.summary(keystrokes, named: "keystroke")
    }

    /// Types `count` keys into `composer` at 30 a second with the refreshes timed; returns when each key went in and how
    /// long its insertion took.
    private func typeKeys(_ count: Int, into composer: ComposerController) async -> TypedKeys {
        meter.reset()
        meter.recording = true
        var starts: [UptimeInstant] = []
        var insertions: [UInt64] = []
        for _ in 0..<count {
            let start = readings.uptime()
            composer.textView.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            insertions.append(readings.uptime().nanoseconds &- start.nanoseconds)
            starts.append(start)
            await pause(Self.keyInterval)
        }
        meter.recording = false
        return TypedKeys(starts: starts, insertions: insertions)
    }

    /// ES-B6: each send's time from Return to the refresh that shows its echo.
    private func sendEchoes(in room: RoomId?, session: AccountSession) async -> [String: JSONValue] {
        guard let room else {
            return ["error": "the seeded root has no room"]
        }
        _ = await open(room, in: session)
        guard let composer = window.pane.composer else {
            return ["error": "the room shows no composer"]
        }
        window.window?.makeFirstResponder(composer.textView)
        var samples: [UInt64] = []
        for index in 0..<pacing.samples {
            let body = "echo \(index)"
            composer.textView.insertText(body, replacementRange: NSRange(location: NSNotFound, length: 0))
            let start = readings.uptime()
            composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            let shown = await RowWatch(scheduler: window.scheduler, readings: readings) { [timeline = window.timeline] in
                timeline.displayed.contains { item in
                    guard case .outgoing(let echo) = item.content else {
                        return false
                    }
                    return echo.body == UserText(body)
                }
            }.wait()
            samples.append(shown.nanoseconds &- start.nanoseconds)
            await pause(pacing.gap)
        }
        return Self.summary(samples, named: "echo")
    }

    /// ES-B11: the CPU time the process used in each phase of idling with the room list and one room shown: the window
    /// frontmost and static, occluded by another window, and minimised. On screen the phases float a window over the app
    /// and send it to the Dock: only with the owner at the Mac (`IdleFront`), otherwise the scenario refuses before it
    /// opens anything. Even then the app activates itself for the first phase only when the run does not ask for the
    /// built-in display (`WindowScreenPlacement.isRequested`): a run that does never takes the focus of someone at the
    /// Mac, and the window is frontmost among Fabric's own; `activated` says which the phases measured.
    private func idle(showing room: RoomId?, session: AccountSession) async -> [String: JSONValue] {
        let front = IdleFront(presentation: presentation, attendance: attendance)
        guard front != .refused else {
            return ["error": .string("app.idleCPU takes the focus on screen and runs only with the owner at the Mac (\(PerfAttendance.ownerPresentArgument))")]
        }
        if let room {
            _ = await open(room, in: session)
        }
        guard let main = window.window else {
            return ["error": "the window is gone"]
        }
        let onScreen = front == .broughtForward
        let activates = Self.activatesForIdle(onScreen: onScreen, runAsksForBuiltin: window.parts.screen.isRequested)
        if activates {
            NSApplication.shared.activate()
        }
        if onScreen {
            main.makeKeyAndOrderFront(nil)
        }
        await pause(pacing.settle)
        let frontmost = await measureCPU()
        let cover = NSWindow(contentRect: main.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        cover.isOpaque = true
        cover.backgroundColor = SystemColour.windowBackground.color
        cover.isReleasedWhenClosed = false
        cover.level = .floating
        if onScreen {
            cover.orderFront(nil)
        }
        await pause(pacing.settle)
        let occluded = await measureCPU()
        cover.orderOut(nil)
        if onScreen {
            main.miniaturize(nil)
        }
        await pause(pacing.settle)
        let minimised = await measureCPU()
        if onScreen {
            main.deminiaturize(nil)
        }
        return ["frontmost": frontmost.json, "occluded": occluded.json, "minimised": minimised.json, "activated": .bool(activates)]
    }

    /// Whether the idle scenario activates the app for its frontmost phase: only on screen, and only when the run does
    /// not ask for the built-in display (a run beside someone at the Mac never takes their focus).
    package static func activatesForIdle(onScreen: Bool, runAsksForBuiltin: Bool) -> Bool {
        onScreen && !runAsksForBuiltin
    }

    /// ES-B13: the physical footprint once the room list and one room are shown and the app has been idle for 5 s.
    private func footprint(showing room: RoomId?, session: AccountSession) async -> [String: JSONValue] {
        if let room {
            _ = await open(room, in: session)
        }
        await pause(pacing.settle)
        do {
            return ["physicalFootprintBytes": .number(JSONNumber(Int64(clamping: try Self.memory.read().current)))]
        } catch {
            return ["error": .string("the footprint could not be read: \(error)")]
        }
    }

    /// ES-B14: the media room scrolled from its newest row to its oldest and back, with the footprint before, at its
    /// peak and after, and the most media interest the timeline held at once beside the rows one screen shows, so the
    /// launcher checks that images are fetched and decoded only near the viewport and that memory returns.
    private func scrollMedia(_ room: RoomId?, in session: AccountSession) async -> [String: JSONValue] {
        guard let room else {
            return ["error": "the seeded root has no room"]
        }
        _ = await open(room, in: session)
        await pause(pacing.settle)
        guard let scrollView = window.timeline.table.enclosingScrollView else {
            return ["error": "the timeline has no scroll view"]
        }
        let start: FootprintReading
        do {
            start = try Self.memory.read()
        } catch {
            return ["error": .string("the footprint could not be read: \(error)")]
        }
        let run = MediaScrollRun(
            scheduler: window.scheduler, meter: meter, scrollView: scrollView, timeline: window.timeline, interest: window.mediaInterest, speed: Self.mediaScrollSpeed,
            limit: pacing.run * 3)
        let walk = await run.run()
        await pause(pacing.settle)
        let end: FootprintReading
        do {
            end = try Self.memory.read()
        } catch {
            return ["error": .string("the footprint could not be read: \(error)")]
        }
        return [
            "startFootprintBytes": .number(JSONNumber(Int64(clamping: start.current))),
            "peakFootprintBytes": .number(JSONNumber(Int64(clamping: end.lifetimeMaximum))),
            "endFootprintBytes": .number(JSONNumber(Int64(clamping: end.current))),
            "maxHeldInterest": .number(JSONNumber(Int64(walk.maxHeldInterest))), "rowsPerScreen": .number(JSONNumber(Int64(walk.rowsPerScreen))),
            "rows": .number(JSONNumber(Int64(walk.rows))), "reachedOldest": .bool(walk.reachedOldest), "reachedNewest": .bool(walk.reachedNewest),
        ]
    }

    /// ES-B20: each thread card's open, from the open (as the replies bar opens it) to the refresh that shows the
    /// thread's replies. Every thread whose root the first room shows is opened once, cold, oldest first; then the last
    /// ones opened, as many as the warm windows hold beside the room's own, are opened again in turn, warm, for the
    /// pacing's samples. The card closes after each open, as its close button closes it.
    private func openThreads(in room: RoomId?, session: AccountSession) async -> [String: JSONValue] {
        guard let room else {
            return ["error": "the seeded root has no room"]
        }
        _ = await open(room, in: session)
        await pause(pacing.settle)
        let roots = window.timeline.displayed.compactMap { item -> EventId? in
            guard let event = item.shownEvent, let header = TimelineRowHeader.header(of: item.content), case .root = header.thread else {
                return nil
            }
            return event
        }
        guard !roots.isEmpty else {
            return ["error": "the first room shows no thread root"]
        }
        let conversation = TimelineKey(account: session.surface.key, room: room, thread: .main)
        var cold: [UInt64] = []
        for root in roots {
            cold.append(await openThread(root, in: conversation))
            window.closeThread()
            await pause(pacing.gap)
        }
        let warmRoots = Array(roots.suffix(WarmTimelines.rooms - 1))
        var warm: [UInt64] = []
        for index in 0..<pacing.samples {
            warm.append(await openThread(warmRoots[index % warmRoots.count], in: conversation))
            window.closeThread()
            await pause(pacing.gap)
        }
        var result = Self.summary(cold, named: "cold")
        result.merge(Self.summary(warm, named: "warm")) { first, _ in first }
        return result
    }

    // MARK: Parts

    /// Opens the thread of `root` in the card as its replies bar does and returns the time to the refresh that shows a
    /// reply under the root.
    private func openThread(_ root: EventId, in conversation: TimelineKey) async -> UInt64 {
        let start = readings.uptime()
        window.openThread(root, in: conversation)
        let shown = await RowWatch(scheduler: window.scheduler, readings: readings) { [card = window.threadCard.timeline] in
            card.model?.thread == .thread(root: root)
                && card.displayed.contains { item in
                    guard let event = item.shownEvent else {
                        return false
                    }
                    return event != root
                }
        }.wait()
        return shown.nanoseconds &- start.nanoseconds
    }

    /// Opens `room` as a click in the list does and returns the time to the refresh that shows its rows.
    private func open(_ room: RoomId, in session: AccountSession) async -> UInt64 {
        let start = readings.uptime()
        session.open(room, origin: .pointer)
        let shown = await RowWatch(scheduler: window.scheduler, readings: readings) { [timeline = window.timeline] in
            timeline.model?.room == room && !timeline.displayed.isEmpty
        }.wait()
        return shown.nanoseconds &- start.nanoseconds
    }

    /// Lets the window run for `duration`.
    private func pause(_ duration: Duration) async {
        try? await clock.sleep(for: duration)
    }

    /// The CPU and wall time of one idle phase.
    private func measureCPU() async -> CPUPhase {
        let cpuStart = readings.processCPU()
        let wallStart = readings.uptime()
        await pause(pacing.run)
        return CPUPhase(
            cpuNanoseconds: readings.processCPU() &- cpuStart,
            wallNanoseconds: readings.uptime().nanoseconds &- wallStart.nanoseconds)
    }

    /// Records 50 text sends a second into `room` until cancelled.
    nonisolated private static func sendLoad(into room: RoomId, sends: SendSubmitter, clock: OpenedClock) async {
        var index = 0
        while !Task.isCancelled {
            index &+= 1
            do {
                let type = try EventType("m.room.message")
                let content = JSONContent.object(["msgtype": "m.text", "body": .string("load \(index)")])
                _ = try await sends.submit(SendRoomEventCommand(room: room, transaction: .generate(), eventType: type, content: content), origin: .ui)
            } catch {
                Log.launch.error("a load send could not be recorded: \(cases: error)")
            }
            try? await clock.sleep(for: loadInterval)
        }
    }

    /// The samples of a series with their p50, p95, p99 and maximum, as `<name>Samples`, `<name>P50` and so on.
    static func summary(_ samples: [UInt64], named name: String) -> [String: JSONValue] {
        let sorted = samples.sorted()
        func rank(_ percent: Int) -> JSONValue {
            guard !sorted.isEmpty else {
                return .null
            }
            let rank = (sorted.count &* percent &+ 99) / 100
            let index = min(sorted.count &- 1, max(0, rank &- 1))
            return .string(String(sorted[index]))
        }
        return [
            "\(name)Samples": .array(samples.map { .string(String($0)) }), "\(name)P50": rank(50), "\(name)P95": rank(95), "\(name)P99": rank(99),
            "\(name)Max": sorted.last.map { .string(String($0)) } ?? .null,
        ]
    }
}

/// What `app.idleCPU` does with the app's place on screen: an offscreen window (the in-process tests) is never brought
/// forward; on screen the app is brought to the front only with the owner at the Mac, and the scenario is refused
/// otherwise, so no unattended run takes the owner's focus or sends a window to the Dock.
nonisolated package enum IdleFront: Sendable, Equatable {
    /// The window is offscreen: the phases run without activating anything.
    case offscreen
    /// On screen with the owner at the Mac: the window comes to the front for the frontmost phase, and the app activates
    /// as `PerfScenarioDriver.activatesForIdle` says.
    case broughtForward
    /// On screen with nobody said to be there: the scenario does not run.
    case refused

    /// The decision for windows `presentation` puts on screen or not, with the owner at the Mac as `attendance` says.
    package init(presentation: SurfacePresentation, attendance: PerfAttendance) {
        switch (presentation, attendance) {
        case (.onScreen, .ownerPresent): self = .broughtForward
        case (.onScreen, .unattended): self = .refused
        case (.offscreen, _): self = .offscreen
        }
    }
}

/// How many samples a scenario takes and how long it waits: the bench's values in a bench bundle, shorter ones in the
/// in-process tests of the driver.
nonisolated package struct PerfScenarioPacing: Sendable, Equatable {
    /// Room switches (warm) and sends measured; ten times as many keystrokes.
    package let samples: Int
    /// The pause between two samples.
    package let gap: Duration
    /// How long the window settles before a measurement.
    package let settle: Duration
    /// How long the timeline scrolls, and how long each idle phase lasts.
    package let run: Duration

    /// Pacing from its parts.
    package init(samples: Int, gap: Duration, settle: Duration, run: Duration) {
        self.samples = samples
        self.gap = gap
        self.settle = settle
        self.run = run
    }

    /// The bench's pacing: 30 samples 300 ms apart (300 keystrokes at 30 a second), 5 s to settle, 30 s of scrolling or
    /// of each idle phase.
    package static let bench = PerfScenarioPacing(samples: 30, gap: .milliseconds(300), settle: .seconds(5), run: .seconds(30))
}

/// The keys a typing run put in.
nonisolated struct TypedKeys: Sendable {
    /// When each key went in.
    let starts: [UptimeInstant]
    /// How long each insertion took, in nanoseconds.
    let insertions: [UInt64]
}

/// What ES-B18's run read in the window.
nonisolated struct FirstSyncTimes: Sendable {
    /// The refresh that showed the first page of rooms.
    let rooms: UptimeInstant
    /// The rooms the list showed then.
    let shown: Int
    /// When the store was first read as `initialized`; nil when it never was.
    let initialized: UptimeInstant?
}

/// One idle phase's CPU and wall time.
nonisolated struct CPUPhase: Sendable {
    /// The process's CPU time in the phase.
    let cpuNanoseconds: UInt64
    /// The phase's wall time.
    let wallNanoseconds: UInt64

    /// The result object.
    var json: JSONValue {
        .object(JSONContent.object(["cpuNanoseconds": .string(String(cpuNanoseconds)), "wallNanoseconds": .string(String(wallNanoseconds))]))
    }
}

/// Waits for the display refresh at which a condition of the window holds, asking for refreshes until then. The
/// scenario's wait is a tracked wait (backbone 3.7) that the refresh resumes.
final class RowWatch: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// Where the refresh's instant is read.
    private let readings: any PerfReadings
    /// The condition.
    private let holds: () -> Bool
    /// The waiting scenario.
    private var waiter: TrackedResumer<UptimeInstant, Never>?

    /// A watch of `holds` at `scheduler`'s refreshes, dating the one that resolves it with `readings`.
    init(scheduler: any FrameScheduling, readings: any PerfReadings, holds: @escaping () -> Bool) {
        self.scheduler = scheduler
        self.readings = readings
        self.holds = holds
    }

    /// The instant of the first refresh at which the condition holds.
    func wait() async -> UptimeInstant {
        await TrackedContinuation.wait { (resumer: TrackedResumer<UptimeInstant, Never>) in
            waiter = resumer
            scheduler.requestFrame(for: self)
        }
    }

    /// One refresh: resolves or asks for the next.
    func frame(_ tick: FrameTick) {
        guard holds() else {
            scheduler.requestFrame(for: self)
            return
        }
        let instant = readings.uptime()
        _ = waiter?.resume(returning: instant)
        waiter = nil
    }
}

/// Moves the timeline's clip view towards older messages at a fixed speed, once per refresh, for a fixed time of
/// display refreshes: each refresh moves the clip view by the distance the time since the previous refresh covers, and
/// the run ends at the first refresh dated `duration` after its first. The dates are the meter's (`FrameMeter`), so a
/// bench bundle scrolls at the display link's pace and frames a test drives by hand scroll for a fixed number of
/// refreshes, however busy the machine is.
package final class ScrollRun: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// Where each refresh's date comes from.
    private let meter: FrameMeter
    /// The timeline's scroll view.
    private let scrollView: NSScrollView
    /// Points per second.
    private let speed: Double
    /// How long it scrolls.
    private let duration: Duration
    /// Where the run stands.
    private var progress = ScrollProgress.awaitingFirstRefresh
    /// The waiting scenario, a tracked wait (backbone 3.7) the last refresh resumes.
    private var waiter: TrackedResumer<Void, Never>?

    /// A run over `scrollView` at `speed` for `duration` of the refreshes `meter` dates.
    package init(scheduler: any FrameScheduling, meter: FrameMeter, scrollView: NSScrollView, speed: Double, duration: Duration) {
        self.scheduler = scheduler
        self.meter = meter
        self.scrollView = scrollView
        self.speed = speed
        self.duration = duration
    }

    /// Scrolls until the time is up.
    package func run() async {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            waiter = resumer
            progress = .awaitingFirstRefresh
            scheduler.requestFrame(for: self)
        }
    }

    /// One refresh: the first starts the run; each later one moves the clip view by the distance the time since the
    /// previous refresh covers, and ends the run once `duration` has passed since the first.
    package func frame(_ tick: FrameTick) {
        let now = meter.refreshDate
        switch progress {
        case .awaitingFirstRefresh:
            progress = .scrolling(start: now, last: now)
            scheduler.requestFrame(for: self)
        case .scrolling(let start, let last):
            let elapsed = Double(now.nanoseconds &- last.nanoseconds) / 1_000_000_000
            let clip = scrollView.contentView
            let target = NSPoint(x: clip.bounds.origin.x, y: max(clip.bounds.origin.y - CGFloat(speed * elapsed), 0))
            clip.scroll(to: target)
            scrollView.reflectScrolledClipView(clip)
            progress = .scrolling(start: start, last: now)
            let total = Duration.nanoseconds(Int64(clamping: now.nanoseconds &- start.nanoseconds))
            guard total < duration else {
                _ = waiter?.resume(returning: ())
                waiter = nil
                return
            }
            scheduler.requestFrame(for: self)
        }
    }
}

/// Where a scroll run stands.
nonisolated private enum ScrollProgress {
    /// Asked for its first refresh, which dates its start.
    case awaitingFirstRefresh
    /// Scrolling since the refresh dated `start`; the previous refresh was dated `last`.
    case scrolling(start: UptimeInstant, last: UptimeInstant)
}

/// Scrolls the media room's timeline to its oldest row and back to its newest at a fixed speed, once per refresh,
/// recording at each refresh the media interest the timeline holds and the rows one screen shows (ES-B14). Going up ends
/// once the clip view is at the top and the timeline's window holds the oldest stored row (nothing more stored before
/// it), going down once it is at the bottom and the window reaches the live end again; either end must hold for half a
/// second of refreshes, so the last rows are laid out, and either direction stops when its time limit runs out. Distances
/// and the time limit follow the meter's refresh dates (`FrameMeter`), as `ScrollRun`'s do: the display link's pace in a
/// bench bundle, a fixed period for frames a test drives by hand.
final class MediaScrollRun: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// Where each refresh's date comes from.
    private let meter: FrameMeter
    /// The timeline's scroll view.
    private let scrollView: NSScrollView
    /// The timeline.
    private let timeline: TimelineViewController
    /// The timeline's media interest.
    private let interest: WindowMediaInterest
    /// Points per second.
    private let speed: Double
    /// How long each direction may take.
    private let limit: Duration
    /// The direction scrolled now.
    private var direction = MediaScrollDirection.towardsOldest
    /// When the current direction started.
    private var started: UptimeInstant
    /// The previous refresh.
    private var last: UptimeInstant
    /// Refreshes in a row at the end of the current direction with no new rows.
    private var settled = 0
    /// The rows shown at the previous refresh.
    private var previousRows = 0
    /// What the walk saw.
    private var walk = MediaScrollWalk()
    /// The waiting scenario, a tracked wait (backbone 3.7) the last refresh resumes.
    private var waiter: TrackedResumer<MediaScrollWalk, Never>?

    /// Refreshes at an end before a direction counts as done: half a second at 60 Hz.
    private static let settledRefreshes = 30

    /// A run over `scrollView` of `timeline` at `speed` of the refreshes `meter` dates, reading `interest`, each direction
    /// bounded by `limit`.
    init(
        scheduler: any FrameScheduling, meter: FrameMeter, scrollView: NSScrollView, timeline: TimelineViewController, interest: WindowMediaInterest,
        speed: Double, limit: Duration
    ) {
        self.scheduler = scheduler
        self.meter = meter
        started = meter.refreshDate
        last = meter.refreshDate
        self.scrollView = scrollView
        self.timeline = timeline
        self.interest = interest
        self.speed = speed
        self.limit = limit
    }

    /// Scrolls to the oldest row and back; returns what it saw.
    func run() async -> MediaScrollWalk {
        await TrackedContinuation.wait { (resumer: TrackedResumer<MediaScrollWalk, Never>) in
            waiter = resumer
            started = meter.refreshDate
            last = started
            scheduler.requestFrame(for: self)
        }
    }

    /// One refresh: records, moves the clip view, and turns or ends at the end of a direction.
    func frame(_ tick: FrameTick) {
        let now = meter.refreshDate
        let elapsed = Double(now.nanoseconds &- last.nanoseconds) / 1_000_000_000
        last = now
        let clip = scrollView.contentView
        let table = timeline.table
        walk.maxHeldInterest = max(walk.maxHeldInterest, interest.held)
        walk.rowsPerScreen = max(walk.rowsPerScreen, table.rows(in: clip.documentVisibleRect).length)
        walk.rows = max(walk.rows, timeline.displayed.count)
        let bottom = max(table.bounds.height - clip.bounds.height, 0)
        let step = CGFloat(speed * elapsed)
        let window = WindowEnds(timeline.model?.content)
        let atEnd: Bool
        switch direction {
        case .towardsOldest:
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(clip.bounds.origin.y - step, 0)))
            atEnd = clip.bounds.origin.y <= 0 && window.holdsOldest
        case .towardsNewest:
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(clip.bounds.origin.y + step, bottom)))
            atEnd = clip.bounds.origin.y >= bottom && window.reachesLiveEnd
        }
        scrollView.reflectScrolledClipView(clip)
        settled = atEnd && timeline.displayed.count == previousRows ? settled + 1 : 0
        previousRows = timeline.displayed.count
        let timedOut = Duration.nanoseconds(Int64(clamping: now.nanoseconds &- started.nanoseconds)) >= limit
        guard settled >= Self.settledRefreshes || timedOut else {
            scheduler.requestFrame(for: self)
            return
        }
        switch direction {
        case .towardsOldest:
            walk.reachedOldest = settled >= Self.settledRefreshes
            direction = .towardsNewest
            settled = 0
            started = now
            scheduler.requestFrame(for: self)
        case .towardsNewest:
            walk.reachedNewest = settled >= Self.settledRefreshes
            _ = waiter?.resume(returning: walk)
            waiter = nil
        }
    }
}

/// Where the timeline's window stands at its two ends.
private struct WindowEnds {
    /// Whether nothing more is stored before the window's first row (a boundary, an unfillable gap offline, or no
    /// stored history at all).
    let holdsOldest: Bool
    /// Whether the window ends at the live end.
    let reachesLiveEnd: Bool

    /// The ends of `content` (none while it loads).
    init(_ content: TimelineContent?) {
        let output: TimelineOutput? =
            switch content {
            case .some(.loaded(let loaded)), .some(.failedKeeping(let loaded, _)): loaded.output
            case .some(.loading), .some(.failed), .none: nil
            }
        guard let output else {
            holdsOldest = false
            reachesLiveEnd = false
            return
        }
        switch output.older {
        case .stored: holdsOldest = false
        case .gap, .boundary, .nothingStored: holdsOldest = true
        }
        switch output.liveEdge {
        case .notAtLiveEnd: reachesLiveEnd = false
        case .continuous, .gapAtEnd, .sealed: reachesLiveEnd = true
        }
    }
}

/// The direction a media scroll moves in.
nonisolated private enum MediaScrollDirection {
    /// Up, towards the room's oldest row.
    case towardsOldest
    /// Down, back to the newest row.
    case towardsNewest
}

/// What a media scroll saw.
nonisolated struct MediaScrollWalk: Sendable {
    /// The most media interest the timeline held at one refresh.
    var maxHeldInterest = 0
    /// The most rows one screen showed.
    var rowsPerScreen = 0
    /// The most rows the timeline held.
    var rows = 0
    /// Whether the oldest row was reached before the time limit.
    var reachedOldest = false
    /// Whether the newest row was reached again before the time limit.
    var reachedNewest = false
}
