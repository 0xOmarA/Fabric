import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricJSON
import FabricNet
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricUI
import FabricVoIP
import QuartzCore
import Foundation
import Synchronization

/// A Keychain in memory: the sealing items the scene places, read and written by `KeyCustodian` as the system Keychain
/// would be, so no test touches the login keychain.
final class MemoryKeychain: KeychainBackend {
    /// The items.
    private let items = Mutex<[KeychainItemName: [UInt8]]>([:])

    /// An empty keychain.
    init() {}

    /// Writes an item as login leaves it.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        items.withLock { $0[item] = bytes }
    }

    /// A keychain holding the items this one holds now: the Keychain of a scene cloned from a template's data root
    /// (`DesignCorpusTemplate`). Nothing written to one later shows in the other.
    func duplicate() -> MemoryKeychain {
        let held = items.withLock { $0 }
        let copy = MemoryKeychain()
        copy.items.withLock { $0 = held }
        return copy
    }

    /// Reads.
    func read(_ item: KeychainItemName) -> KeychainRead {
        items.withLock { items in items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound) }
    }

    /// Adds without replacing.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        items.withLock { items in
            guard items[item] == nil else {
                return .duplicateItem
            }
            items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Replaces an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        items.withLock { items in
            guard items[item] != nil else {
                return .itemNotFound
            }
            items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        items.withLock { items in items.removeValue(forKey: item) == nil ? .itemNotFound : .success }
    }
}

/// A presenter with permission that delivers nothing and counts its adds.
actor QuietPresenter: NotificationPresenter {
    /// The number of adds.
    private(set) var adds = 0

    /// No adds yet.
    init() {}

    /// Authorized.
    func authorization() async -> PresenterAuthorization {
        .authorized
    }

    /// Already authorized; never shows a prompt.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .granted
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Counts the add.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        adds += 1
    }

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}

/// This Mac, with fixed answers.
struct FixedHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x12, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x21, count: 16))
    }
}

/// Input happened a second ago, always.
struct RecentInput: InputIdleSource {
    /// One second.
    func idleNow() -> Duration {
        .seconds(1)
    }
}

/// The milestones of one launch, in order, waking the scene's wake at each one so `settle` sees them.
final class RecordedMilestones: LaunchRecording {
    /// The milestones.
    private let recorded = Mutex<[LaunchMilestone]>([])
    /// Woken by each milestone: the scene's wake.
    private let added: WakeSignal

    /// Nothing recorded, waking `wake` at each milestone.
    init(wake: WakeSignal = WakeSignal()) {
        added = wake
    }

    /// The milestones so far.
    var milestones: [LaunchMilestone] {
        recorded.withLock { $0 }
    }

    /// Records one milestone.
    func record(_ milestone: LaunchMilestone) {
        recorded.withLock { $0.append(milestone) }
        added.notify()
    }

    /// The index of the first milestone of `kind`, if any.
    func index(of kind: String) -> Int? {
        milestones.firstIndex { $0.kind == kind }
    }
}

/// Records the queue's requests to bring the app forward.
@MainActor
final class RecordedActivations: ApplicationActivating {
    /// The number of requests.
    private(set) var count = 0

    /// None yet.
    init() {}

    /// Counts the request.
    func activateForDestination() {
        count += 1
    }
}

/// An exporter that writes one line per export into the chosen file and remembers the destinations.
final class RecordedExports: LogExporting {
    /// The destinations written.
    private let written = Mutex<[URL]>([])

    /// None yet.
    init() {}

    /// The destinations written so far.
    var destinations: [URL] {
        written.withLock { $0 }
    }

    /// Writes one line to `destination`.
    func export(to destination: URL) async -> LogExportOutcome {
        do {
            try Data("exported\n".utf8).write(to: destination)
        } catch {
            return .failed(.destinationUnwritable)
        }
        written.withLock { $0.append(destination) }
        return .written(LogExportSummary(scope: .thisProcess, entries: 1))
    }
}

/// A save panel that always chooses one file of the test's scratch folder.
struct ChosenFile: FileChoosing {
    /// The file.
    let url: URL

    /// The file, at once.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(url)
    }

    /// Nothing to import.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// No picture.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }
}

/// Frame sources the test drives by hand, one per window, standing in for the display link.
@MainActor
final class HandFrames: FrameSourceMaking {
    /// The sources made, in order.
    private(set) var sources: [HandFrameSource] = []
    /// Woken whenever a source is asked for refreshes: the scene's wake.
    private let wake: WakeSignal

    /// None yet; a source asked for refreshes wakes `wake`.
    init(wake: WakeSignal = WakeSignal()) {
        self.wake = wake
    }

    /// A hand-driven source for `window`.
    func makeSource(for window: NSWindow) -> any FrameSource {
        let source = HandFrameSource(wake: wake)
        sources.append(source)
        return source
    }

    /// Runs a refresh of the newest window's source each time the scheduler asks for one until `done` holds after one;
    /// it waits on the scheduler's resume signal between frames, so it ends on events only.
    func refreshAsRequested(until done: () -> Bool) async {
        guard let source = sources.last else {
            return
        }
        await source.refreshAsRequested(until: done)
    }
}

/// A frame source the test drives by hand: the scheduler resumes it when a client asks for a frame and pauses it when
/// none waits, and the test runs one refresh at a time, so frames are counted rather than timed.
@MainActor
final class HandFrameSource: FrameSource {
    /// The scheduler's refresh handler.
    private var handler: (@MainActor () -> Void)?
    /// Whether the scheduler wants refreshes.
    private(set) var running = false
    /// Tests waiting for the source to be resumed.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Refreshes run.
    private(set) var refreshes = 0
    /// Woken when the scheduler asks for refreshes.
    private let wake: WakeSignal

    /// A paused source that wakes `wake` when the scheduler resumes it.
    init(wake: WakeSignal = WakeSignal()) {
        self.wake = wake
    }

    /// Keeps the scheduler's handler.
    func connect(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    /// The scheduler wants refreshes: wakes waiting tests.
    func resume() {
        running = true
        wake.notify()
        let waiting = waiters
        waiters.removeAll()
        waiting.forEach { $0.resume() }
    }

    /// The scheduler wants no refresh.
    func pause() {
        running = false
    }

    /// One refresh.
    func refresh() {
        refreshes += 1
        handler?()
    }

    /// Runs one refresh each time the scheduler asks for one until `done` holds, or the test is cancelled. Between
    /// frames it suspends on the scheduler's resume signal (a real request) and never yields in a loop, so the wait ends
    /// on the frames the window's clients asked for, not on how often other work got to run.
    func refreshAsRequested(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await untilRunning()
            refresh()
        }
    }

    /// Suspends until the scheduler wants a refresh (at once when it does) or the test is cancelled.
    private func untilRunning() async {
        guard !running, !Task.isCancelled else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.wakeAll() }
        }
    }

    /// Wakes every waiting test.
    private func wakeAll() {
        let waiting = waiters
        waiters.removeAll()
        waiting.forEach { $0.resume() }
    }
}

/// The system browser sheet as a test scripts it: each session the sign-in opens is recorded and ends with the
/// callback URL the test hands it, or never, so OAuth and single sign-on run without a browser.
final class ScriptedBrowser: WebAuthSessionStarting {
    /// The sessions started, in order.
    private(set) var requests: [WebAuthRequest] = []
    /// The end handler of the session started last, until it ends.
    private var ending: (@MainActor (WebAuthSessionEnd) -> Void)?

    /// A browser with no session.
    init() {}

    /// Records the session; it ends when the test calls `end(_:)`.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        requests.append(request)
        ending = ended
        return true
    }

    /// Forgets the session without ending it.
    func cancel() {
        ending = nil
    }

    /// Ends the session started last as `end`.
    func end(_ end: WebAuthSessionEnd) {
        let ended = ending
        ending = nil
        ended?(end)
    }
}

/// The questions of the window's commands as a test answers them: each answer is set before the command runs, and every
/// question asked is recorded, so a command's effect is checked without a sheet.
final class ScriptedPrompts: WindowPrompting {
    /// The answer to confirmations.
    var confirmation = PromptAnswer.confirmed
    /// The answer to the reaction choice.
    var reaction = ReactionChoice.cancelled
    /// The answer to the person prompt.
    var person = PersonAnswer.cancelled
    /// The confirmations asked, in order.
    private(set) var confirmations: [Confirmation] = []
    /// The reaction lists offered, in order.
    private(set) var reactionChoices: [[String]] = []
    /// How often the person prompt was shown.
    private(set) var personPrompts = 0
    /// The messages the window told the user, in order.
    private(set) var informations: [String] = []
    /// The restriction alerts the window showed, in order.
    private(set) var alerts: [RestrictionAlert] = []
    /// The button the restriction alert is answered with.
    var alertAnswer = RestrictionAlertButton.ok

    /// Prompts answering cancel to everything until told otherwise.
    init() {}

    /// Records the question and answers it.
    func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt {
        confirmations.append(question)
        answer(confirmation)
        return .gone
    }

    /// Records the offer and answers it.
    func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt {
        reactionChoices.append(choices)
        answer(reaction)
        return .gone
    }

    /// Cancels the Location sheet.
    func confirmLocation(_ position: LocationPreview, on window: NSWindow?, answer: @escaping @MainActor (LocationAnswer) -> Void) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

    /// Cancels the composer's Add Link and counts it.
    func askForLink(text: String, on window: NSWindow?, answer: @escaping @MainActor (LinkAnswer) -> Void) -> ShownPrompt {
        linkPrompts += 1
        answer(.cancelled)
        return .gone
    }

    /// Times the composer's Add Link was asked.
    private(set) var linkPrompts = 0

    /// Records the prompt and answers it.
    func askForPerson(on window: NSWindow?, answer: @escaping @MainActor (PersonAnswer) -> Void) -> ShownPrompt {
        personPrompts += 1
        answer(person)
        return .gone
    }

    /// Records the restriction alert and answers it with `alertAnswer`.
    func alert(_ alert: RestrictionAlert, on window: NSWindow?, answer: @escaping @MainActor (RestrictionAlertButton) -> Void) -> ShownPrompt {
        alerts.append(alert)
        answer(alertAnswer)
        return .gone
    }

    /// Records the message.
    func inform(_ message: String, on window: NSWindow?) -> ShownPrompt {
        informations.append(message)
        return .gone
    }
}

/// The call media of the scene: an engine that answers at once and records the media sessions it prepared, and no
/// pictures, so calls run through the production registry, signalling and surfaces without WebRTC or a device.
final class ScriptedCallMedia: CallMediaMaking {
    /// The engine.
    let engine = ScriptedCallEngine()

    /// Media with no session yet.
    init() {}

    /// The engine, no pictures, no picked screens and no picker.
    func media() -> CallMediaParts {
        CallMediaParts(engine: engine, surfaces: NoCallPictures(), screens: NoPickedScreens(), picker: NoScreenPicker())
    }
}

/// No screen picker: the scene never shows `SCContentSharingPicker`, so every pick is cancelled.
final class NoScreenPicker: ScreenSharePicking {
    /// A picker that shows nothing.
    init() {}

    /// Nothing is chosen.
    func pick() async -> ScreenPick {
        .cancelled
    }
}

/// No screen picked: the scene renders windows without `SCContentSharingPicker`, so nothing is ever registered.
final class NoPickedScreens: ScreenContentChoices {
    /// Nothing picked.
    init() {}

    /// A selection that names nothing, since the scene never captures a screen.
    func register(_ content: PickedScreenContent) -> ScreenShareSelection {
        ScreenShareSelection(contentID: "unpicked")
    }

    /// Nothing to forget.
    func forget(_ selection: ScreenShareSelection) {}

    /// No selection is held.
    func holds(_ selection: ScreenShareSelection) -> Bool {
        false
    }
}

/// A media engine that answers at once and records the sessions it prepared and ended. Each session's event stream
/// stays open until the session ends, and reports the connection only when the corpus asks (`connect(_:)`), so a call
/// is in progress exactly when the corpus says the network connected it.
final class ScriptedCallEngine: CallMediaEngine {
    /// Sessions prepared and ended.
    private let state = Mutex(ScriptedEngineRecord())

    /// The sessions prepared, in order.
    var prepared: [MediaSessionID] {
        state.withLock { $0.prepared }
    }

    /// The capture plans of the prepared sessions, in order.
    var plans: [CapturePlan] {
        state.withLock { $0.plans }
    }

    /// Creates a session.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        state.withLock { state in
            let session = MediaSessionID(UInt64(state.prepared.count + 1))
            state.prepared.append(session)
            state.plans.append(request.capture)
            return session
        }
    }

    /// An offer with one audio section.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        SignallingPayload(SessionDescription(type: .offer, sdp: Self.sdp))
    }

    /// An answer with one audio section.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        SignallingPayload(SessionDescription(type: .answer, sdp: Self.sdp))
    }

    /// Accepts any answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {}

    /// Ignores remote candidates.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Ignores holds: these calls are never renegotiated.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {}

    /// Adds nothing: these calls are never renegotiated.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {}

    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Ignores mute changes.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}
    /// Sends no tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {}

    /// Ignores stream descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Shares nothing: these calls are never placed by sharing.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {}

    /// The session's events, open until the session ends; an ended session's stream ends at once.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        let open = state.withLock { state in
            guard !state.ended.contains(session) else {
                return false
            }
            state.streams[session] = events.continuation
            return true
        }
        if !open {
            events.continuation.finish()
        }
        return events.stream
    }

    /// Reports that the network connected `session`'s call.
    func connect(_ session: MediaSessionID) {
        let stream = state.withLock { $0.streams[session] }
        stream?.yield(.connection(.connected))
    }

    /// Records the end and ends the session's events.
    func end(_ session: MediaSessionID) async {
        let stream = state.withLock { state in
            state.ended.append(session)
            return state.streams.removeValue(forKey: session)
        }
        stream?.finish()
    }

    /// An SDP with one audio section.
    static let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
}

/// What the scripted engine recorded.
private struct ScriptedEngineRecord {
    /// Sessions prepared, in order.
    var prepared: [MediaSessionID] = []
    /// Their capture plans.
    var plans: [CapturePlan] = []
    /// Sessions ended, in order.
    var ended: [MediaSessionID] = []
    /// The open event streams, by session.
    var streams: [MediaSessionID: TrackedStream<CallMediaEvent>.Continuation] = [:]
}

/// No pictures: the call window shows its controls only.
struct NoCallPictures: CallVideoSurfaces {
    /// None.
    func remoteVideo(for session: MediaSessionID) -> NSView? {
        nil
    }

    /// None.
    func localPreview(for session: MediaSessionID) -> CALayer? {
        nil
    }

    /// Nothing to sample.
    func setQualitySampling(_ visibility: WindowVisibility, for session: MediaSessionID) {}
}

/// Records the System Settings panes the window asked for instead of opening System Settings.
@MainActor
final class RecordedSettingsPanes: SystemSettingsOpening {
    /// The panes asked for, in order.
    private(set) var opened: [SystemSettingsPane] = []

    /// None yet.
    init() {}

    /// Records `pane`.
    func open(_ pane: SystemSettingsPane) {
        opened.append(pane)
    }
}

/// Fabric as the active application, as the user sees it while looking at the window: the ring mirror shows for every
/// ring (DESIGN.md 3.25.3), whatever the test process's own activation is.
final class ActiveApplication: AppActivitySource {
    /// Always active.
    init() {}

    /// Active.
    var current: AppActivity {
        .active
    }

    /// The activity never changes.
    func observe(_ onChange: @escaping @MainActor (AppActivity) -> Void) -> ActivityObservation {
        ActivityObservation()
    }
}
