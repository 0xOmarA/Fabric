import AppKit
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricUI
import FabricVoIP
import QuartzCore
import Foundation
import Synchronization

/// The operating-system side of the app's composition in a capability test: one double per row of `AppSystem`'s and
/// `InterfaceParts`' test column, and nothing else. Each stands where macOS would answer (the display link, the
/// Keychain's host, the save panel, the browser sheet, System Settings, VoiceOver, the call media engine), so
/// everything above them is the shipping composition. None of them is a subject of a capability test.

/// Frame sources the test drives, one per window, standing in for the display link: the composed host runs a frame
/// whenever the newest window's scheduler asks for one (`ComposedAppHost.settle()`).
@MainActor
final class HandFrames: FrameSourceMaking {
    /// The sources made, in order.
    private(set) var sources: [HandFrameSource] = []

    /// None yet.
    init() {}

    /// A hand-driven source for `window`.
    func makeSource(for window: NSWindow) -> any FrameSource {
        let source = HandFrameSource()
        sources.append(source)
        return source
    }

    /// Whether the newest window's scheduler wants a frame.
    var frameWanted: Bool {
        sources.last?.running == true
    }

    /// Runs one refresh of the newest window's source.
    func refresh() {
        sources.last?.refresh()
    }
}

/// A frame source the test drives: the scheduler resumes it when a client asks for a frame and pauses it when none
/// waits, and the host runs one refresh at a time, so frames are counted rather than timed.
@MainActor
final class HandFrameSource: FrameSource {
    /// The scheduler's refresh handler.
    private var handler: (@MainActor () -> Void)?
    /// Whether the scheduler wants refreshes.
    private(set) var running = false

    /// A paused source.
    init() {}

    /// Keeps the scheduler's handler.
    func connect(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    /// The scheduler wants refreshes.
    func resume() {
        running = true
    }

    /// The scheduler wants none.
    func pause() {
        running = false
    }

    /// One refresh.
    func refresh() {
        handler?()
    }
}

/// The launch milestones, in order.
final class RecordedMilestones: LaunchRecording {
    private let recorded = Mutex<[String]>([])

    /// None yet.
    init() {}

    /// Records one milestone's kind.
    func record(_ milestone: LaunchMilestone) {
        recorded.withLock { $0.append(milestone.kind) }
    }

    /// Whether a milestone of `kind` was recorded.
    func contains(_ kind: String) -> Bool {
        recorded.withLock { $0.contains(kind) }
    }
}

/// Export Logs writes nothing: no capability test exports logs yet.
struct NoLogExport: LogExporting {
    /// Refuses the destination.
    func export(to destination: URL) async -> LogExportOutcome {
        .failed(.destinationUnwritable)
    }
}

/// The open and save panels as the test answers them: the picture Choose Photo… picks when the test set one, the place
/// the save panel answers when the test set one (nothing by default, as Cancel does), with the names it offered
/// recorded; no import source.
@MainActor
final class ScriptedFiles: FileChoosing {
    /// The picture the next Choose Photo… picks; nil cancels its panel.
    var picture: URL?
    /// How many times a picture was asked for.
    private(set) var pictureAsks = 0
    /// The place the save panel answers; nil cancels.
    var destination: URL?
    /// The names the save panel offered, in order.
    private(set) var suggestedNames: [String] = []

    /// Nothing scripted.
    init() {}

    /// The windows the save panel was asked on, in order.
    private(set) var exportWindows: [NSWindow?] = []

    /// Records the offered name and the window, and answers `destination`.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        suggestedNames.append(suggestedName)
        exportWindows.append(window)
        chosen(destination)
    }

    /// Nothing chosen.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        pictureAsks += 1
        chosen(picture)
    }
}

/// Counts the queue's requests to bring the app forward.
@MainActor
final class RecordedActivations: ApplicationActivating {
    /// The requests so far.
    private(set) var count = 0

    /// None yet.
    init() {}

    /// Counts the request.
    func activateForDestination() {
        count += 1
    }
}

/// The system browser sheet of OAuth and single sign-on: it records each session and never ends one, since the
/// capability tests sign in with a password.
@MainActor
final class RecordedBrowser: WebAuthSessionStarting {
    /// The sessions started, in order.
    private(set) var requests: [WebAuthRequest] = []

    /// None yet.
    init() {}

    /// Records the session.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        requests.append(request)
        return true
    }

    /// Nothing to cancel.
    func cancel() {}
}

/// The questions of the window's commands, each answered as the test set it beforehand and recorded.
@MainActor
final class ScriptedPrompts: WindowPrompting {
    var confirmation = PromptAnswer.confirmed
    /// The address the user types into the composer's Add Link, keeping the words the prompt starts with; nil cancels.
    var linkAddress: String?
    /// The selections Add Link was asked with, in order.
    private(set) var linkTexts: [String] = []
    /// The description the user writes in the Location sheet before sending; nil cancels it.
    var locationDescription: String?
    /// The positions the Location sheet showed, in order.
    private(set) var locationPreviews: [LocationPreview] = []
    /// The questions asked, in order.
    private(set) var confirmations: [Confirmation] = []
    /// The messages the window told the user, in order.
    private(set) var informations: [String] = []
    /// The restriction alerts the window showed, in order.
    private(set) var alerts: [RestrictionAlert] = []
    /// The button the restriction alert is answered with.
    var alertAnswer = RestrictionAlertButton.ok
    /// The reaction the user picks when asked, when the window offers it; nil cancels the choice.
    var reaction: String?
    /// Whether a reaction is asked with the app's own emoji picker, shown in the window from the control the request
    /// came from, for the test to choose in as a person does (`reaction` is not used then).
    var showsRealPicker = false
    /// The reactions each choice offered, in order.
    private(set) var reactionChoices: [[String]] = []
    /// The conversation the user picks when Forward… asks, when the chooser offers it; nil cancels the choice.
    var conversation: RoomId?
    /// The conversations each Forward… chooser offered, in order.
    private(set) var conversationChoices: [[ConversationChoice]] = []
    /// The day the user picks when Jump to Date… asks.
    var date = DateAnswer.cancelled
    /// The latest day each Jump to Date… calendar offered, in order.
    private(set) var dateLimits: [Date] = []
    /// The calendar each Jump to Date… calendar was drawn in, in order.
    private(set) var dateCalendars: [Calendar] = []
    /// The answer to questions asked with a reason field (Remove…, Ban…, Unban…, Report…).
    var reasonAnswer = ReasonAnswer.cancelled
    /// The questions asked with a reason field, in order.
    private(set) var reasonQuestions: [Confirmation] = []
    /// The option the user picks in a menu question, by its title; nil cancels.
    var optionTitle: String?
    /// Titles picked ahead of `optionTitle`, one per question that offers one of them, first offered first.
    var optionTitles: [String] = []
    /// The person the user picks in a role member question; nil cancels.
    var roleMember: PersonSuggestion?
    /// The menu questions asked, with their options, in order.
    private(set) var optionQuestions: [(question: Confirmation, options: [String])] = []
    /// The answers to text questions, taken in order; once none is left the question is cancelled.
    var textAnswers: [ReasonAnswer] = []

    /// Prompts that confirm until told otherwise.
    init() {}

    /// Records the question and answers it.
    func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt {
        confirmations.append(question)
        answer(confirmation)
        return .gone
    }

    /// With `showsRealPicker`, shows the app's own emoji picker from `anchor` (the window's content when nil), whose
    /// choice answers; otherwise as `chooseReaction(from:on:answer:)`.
    func chooseReaction(from choices: [String], anchor: NSView?, source: CGRect?, on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt {
        guard showsRealPicker, let from = anchor ?? window?.contentView else {
            return chooseReaction(from: choices, on: window, answer: answer)
        }
        reactionChoices.append(choices)
        // The picker answers through `answer` whenever it is chosen in or closed; the prompt itself is not held, as the
        // double's other prompts are not (a capability test builds no presentation type of the app's).
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen, frequentlyUsed: choices)
        picker.onChoose = { emoji in answer(.chosen(emoji)) }
        picker.onCancel = { answer(.cancelled) }
        picker.show(from: from, placement: .reaction(rect: anchor == nil ? from.bounds.insetBy(dx: from.bounds.midX, dy: from.bounds.midY) : source))
        return .gone
    }

    /// Records the choices and picks `reaction` among them, or cancels.
    func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt {
        reactionChoices.append(choices)
        if let reaction, choices.contains(reaction) {
            answer(.chosen(reaction))
        } else {
            answer(.cancelled)
        }
        return .gone
    }

    /// Records the choices and picks `conversation` among them, or cancels.
    func chooseConversation(
        _ request: ForwardRequest, on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt {
        let prompt = ShownPrompt { answer(.cancelled) }
        request.ready = { [weak self, weak prompt] choices, message in
            guard let self, let prompt, prompt.isShown else { return }
            self.conversationChoices.append(choices)
            prompt.answered()
            if let conversation = self.conversation, choices.contains(where: { $0.room == conversation }) {
                answer(.chosen(conversation))
            } else {
                answer(.cancelled)
            }
        }
        return prompt
    }

    /// Records the question and picks `optionTitle` among its options.
    func chooseOption(
        _ question: Confirmation, options: [String], selected: Int?, on window: NSWindow?, answer: @escaping @MainActor (OptionAnswer) -> Void
    ) -> ShownPrompt {
        optionQuestions.append((question, options))
        if let queued = optionTitles.firstIndex(where: options.contains), let index = options.firstIndex(of: optionTitles[queued]) {
            optionTitles.remove(at: queued)
            answer(.chosen(index))
        } else if let optionTitle, let index = options.firstIndex(of: optionTitle) {
            answer(.chosen(index))
        } else {
            answer(.cancelled)
        }
        return .gone
    }

    /// Picks `roleMember`, as the user would from the picker's suggestions.
    func chooseRoleMember(
        _ question: Confirmation, picker: RoomRoleMemberPicker, on window: NSWindow?, answer: @escaping @MainActor (PersonSuggestion?) -> Void
    ) -> ShownPrompt {
        answer(roleMember)
        return .gone
    }

    /// Answers the next of `textAnswers`.
    func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        answer(textAnswers.isEmpty ? .cancelled : textAnswers.removeFirst())
        return .gone
    }

    /// Records the question and answers `reasonAnswer`.
    func askWithReason(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void) -> ShownPrompt {
        reasonQuestions.append(question)
        answer(reasonAnswer)
        return .gone
    }

    /// Records the calendar's limit and picks `date`.
    func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt {
        dateLimits.append(latest)
        dateCalendars.append(calendar)
        answer(date)
        return .gone
    }

    /// Records the position and sends it with `locationDescription`, or cancels.
    func confirmLocation(_ position: LocationPreview, on window: NSWindow?, answer: @escaping @MainActor (LocationAnswer) -> Void) -> ShownPrompt {
        locationPreviews.append(position)
        answer(locationDescription.map { .send(description: $0) } ?? .cancelled)
        return .gone
    }

    /// Records the selection and answers with `link`.
    func askForLink(text: String, existingAddress: String?, on window: NSWindow?, answer: @escaping @MainActor (LinkAnswer) -> Void) -> ShownPrompt {
        linkTexts.append(text)
        guard let address = linkAddress, let url = try? LinkURL(address) else {
            answer(.cancelled)
            return .gone
        }
        answer(.link(url, text: text))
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

/// VoiceOver as the app's announcements see it: always running, so what the window announces is recorded whatever the
/// Mac the test runs on has on (DESIGN.md 3.32.6: announcements go out only while VoiceOver runs).
@MainActor
final class VoiceOverRunning: ScreenReaderStatus {
    var state: ScreenReaderState {
        .running
    }

    init() {}
}

/// Records what the window posted to VoiceOver.
@MainActor
final class RecordedAnnouncements: AccessibilityPosting {
    /// The texts announced, in order.
    private(set) var spoken: [String] = []

    /// None yet.
    init() {}

    /// Ignores the notification.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {}

    /// Records `text`.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        spoken.append(text)
    }
}

/// Fabric as the active application, whatever the test process's own activation is.
@MainActor
final class ActiveApplication: AppActivitySource {
    /// Always active.
    init() {}

    var current: AppActivity {
        .active
    }

    /// The activity never changes.
    func observe(_ onChange: @escaping @MainActor (AppActivity) -> Void) -> ActivityObservation {
        ActivityObservation()
    }
}

/// The call media: an engine that refuses every session, and no pictures, so the account's calls compose without
/// WebRTC or a device. A calls capability test replaces it with an engine that answers.
@MainActor
final class RefusingCallMedia: CallMediaMaking {
    /// Media with no session.
    init() {}

    /// The refusing engine, no pictures, no picked screens and no picker.
    func media() -> CallMediaParts {
        CallMediaParts(engine: RefusingCallEngine(), surfaces: NoCallPictures(), screens: NoPickedScreens(), picker: NoScreenPicker())
    }
}

/// A media engine that refuses to prepare a session; every other call concerns a session it never made.
final class RefusingCallEngine: CallMediaEngine {
    init() {}

    /// Refuses.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        throw .unknownSession
    }

    /// Refuses.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        throw .unknownSession
    }

    /// Refuses.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        throw .unknownSession
    }

    /// Refuses.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        throw .unknownSession
    }

    /// Nothing to add.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Nothing held.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {}

    /// Refuses.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        throw .unknownSession
    }

    /// Nothing to remove.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Nothing to roll back.
    func rollback(_ session: MediaSessionID) async {}

    /// Nothing muted.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}
    /// Sends no tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {}

    /// Nothing described.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Refuses.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {
        throw .unknownSession
    }

    /// An ended stream: no session exists.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        events.continuation.finish()
        return events.stream
    }

    /// Nothing to end.
    func end(_ session: MediaSessionID) async {}
}

/// No pictures.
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

/// No screen picker: every pick is cancelled.
final class NoScreenPicker: ScreenSharePicking {
    /// A picker that shows nothing.
    init() {}

    /// Nothing chosen.
    func pick() async -> ScreenPick {
        .cancelled
    }
}

/// No screen picked.
final class NoPickedScreens: ScreenContentChoices {
    /// Nothing picked.
    init() {}

    /// A selection that names nothing.
    func register(_ content: PickedScreenContent) -> ScreenShareSelection {
        ScreenShareSelection(contentID: "unpicked")
    }

    /// Nothing to forget.
    func forget(_ selection: ScreenShareSelection) {}

    /// Nothing held.
    func holds(_ selection: ScreenShareSelection) -> Bool {
        false
    }
}

/// This Mac, with fixed answers.
struct FixedHost: HostIdentitySource {
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x15, count: 16))
    }

    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x51, count: 16))
    }
}

/// The time since the last input in the session, a second until the test moves it: the user is at the Mac until a
/// test says they left it.
final class SessionInput: InputIdleSource {
    /// The idle time, behind the lock.
    private let idle = Mutex(Duration.seconds(1))

    /// The idle time now.
    func idleNow() -> Duration {
        idle.withLock { $0 }
    }

    /// The last input is `ago` old from now on.
    func lastInput(_ ago: Duration) {
        idle.withLock { $0 = ago }
    }
}

/// Where a capability app's operating-system events come from.
enum SessionEventSource: Sendable {
    /// None: the stream ends at once, as most tests need nothing of the session.
    case none
    /// A `PostedSystemEvents` the test posts a lock, an unlock, sleep and wake to.
    case posted
}

/// The operating system's session events as a test posts them: a lock, an unlock, sleep and wake reach the app's
/// runtime as `WorkspaceSystemEvents` delivers them, and nothing else does.
final class PostedSystemEvents: SystemEvents {
    /// The streams handed out.
    private let subscribers = Mutex<[TrackedStream<SystemEvent>.Continuation]>([])

    /// A source that has posted nothing.
    init() {}

    /// The events from now on.
    func events() -> TrackedStream<SystemEvent> {
        let pair = TrackedStream<SystemEvent>.makeStream()
        let continuation = pair.continuation
        subscribers.withLock { $0.append(continuation) }
        return pair.stream
    }

    /// Delivers `event` to every subscriber.
    func post(_ event: SystemEvent) {
        for subscriber in subscribers.withLock({ $0 }) {
            subscriber.yield(event)
        }
    }
}

/// Input happened a second ago, always: the user is at the Mac.
struct RecentInput: InputIdleSource {
    /// One second.
    func idleNow() -> Duration {
        .seconds(1)
    }
}
