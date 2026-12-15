import AppKit
import FabricAccount
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Synchronization

@testable import FabricUI

/// Identifiers the composer tests share.
enum ComposerFixture {
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The room.
    static let room = try! RoomId("!composer:example.org")
    /// Alice.
    static let alice = try! UserId("@alice:example.org")
    /// The draft key of the room's main timeline.
    static let draftKey = DraftKey(account: account, room: room, thread: .main)
}

/// A gate tasks wait at until the test opens it; the test can wait, on a real signal, until a number of tasks wait.
final class ComposerGate: Sendable {
    /// Waiting continuations, the gate's state and the test's own waiters.
    private let state = Mutex(ComposerGateState())

    /// A closed gate.
    init() {}

    /// Waits until the gate opens (at once when it is open).
    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume = state.withLock { state -> Bool in
                if state.isOpen {
                    return true
                }
                state.waiting.append(continuation)
                let ready = state.watchers.filter { state.waiting.count >= $0.count }
                state.watchers.removeAll { state.waiting.count >= $0.count }
                ready.forEach { $0.continuation.resume() }
                return false
            }
            if resume {
                continuation.resume()
            }
        }
    }

    /// Lets every waiting task through, and every later one.
    func open() {
        let waiting = state.withLock { state in
            state.isOpen = true
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    /// Lets the waiting tasks through and stays closed for later ones.
    func releaseWaiting() {
        let waiting = state.withLock { state in
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    /// The number of tasks waiting now.
    var waitingCount: Int {
        state.withLock { $0.waiting.count }
    }

    /// Suspends until at least `count` tasks wait, or until the test is cancelled (its time limit ran out), so a
    /// wait for a task that never comes ends in a failed expectation instead of a hung run.
    func untilWaiting(_ count: Int) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = state.withLock { state -> Bool in
                    if state.waiting.count >= count || Task.isCancelled {
                        return true
                    }
                    state.watchers.append(ComposerGateWatcher(id: id, count: count, continuation: continuation))
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let watcher = state.withLock { state -> ComposerGateWatcher? in
                state.watchers.firstIndex { $0.id == id }.map { state.watchers.remove(at: $0) }
            }
            watcher?.continuation.resume()
        }
    }
}

/// The gate's state.
private struct ComposerGateState {
    /// Whether the gate is open.
    var isOpen = false
    /// Tasks waiting to pass.
    var waiting: [CheckedContinuation<Void, Never>] = []
    /// Tests waiting for a number of waiting tasks.
    var watchers: [ComposerGateWatcher] = []
}

/// A test waiting until `count` tasks wait.
private struct ComposerGateWatcher {
    /// Which wait this is, so its cancellation resumes it alone.
    let id: UUID
    /// The number awaited.
    let count: Int
    /// The test's continuation.
    let continuation: CheckedContinuation<Void, Never>
}

/// A message sender that records each send, waits at a gate, then fails with a chosen failure or succeeds.
final class GatedSender: MessageSending {
    /// The failure every send ends with, if any.
    private let failure: CommandSubmitFailure?
    /// Where sends wait, if anywhere.
    let gate: ComposerGate
    /// The sends received.
    private let received = Mutex<[SendRoomEventCommand]>([])

    /// A sender failing with `failure` (or succeeding when nil) once `gate` opens.
    init(failing failure: CommandSubmitFailure?, gate: ComposerGate) {
        self.failure = failure
        self.gate = gate
    }

    /// The sends received, in order.
    var sent: [SendRoomEventCommand] {
        received.withLock { $0 }
    }

    /// Records `send`, waits at the gate, then fails or succeeds.
    func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure) {
        received.withLock { $0.append(send) }
        await gate.pass()
        if let failure {
            throw failure
        }
    }
}

/// Drafts in memory, recording every save and delete; a test can wait for a number of saves.
final class RecordingDrafts: DraftStoring {
    /// The drafts, the records and the tests waiting for saves.
    private let state: Mutex<RecordedDrafts>

    /// Where a read of a draft waits, as a slow store would; nil reads at once.
    private let readGate: ComposerGate?

    /// Drafts holding `initial`, each read waiting at `readGate` when one is given.
    init(initial: [DraftKey: RichDocument] = [:], readGate: ComposerGate? = nil) {
        state = Mutex(RecordedDrafts(stored: initial))
        self.readGate = readGate
    }

    /// Every save, in order.
    var saves: [RichDocument] {
        state.withLock { $0.saves }
    }

    /// Every delete, in order.
    var deletes: [DraftKey] {
        state.withLock { $0.deletes }
    }

    /// Records and keeps the save.
    func save(_ document: RichDocument, for key: DraftKey) async throws(DraftStoreFailure) {
        let reached = state.withLock { state in
            state.saves.append(document)
            state.stored[key] = document
            state.sending[key] = nil
            let count = state.saves.count
            let reached = state.watchers.filter { count >= $0.count }
            state.watchers.removeAll { count >= $0.count }
            return reached
        }
        reached.forEach { $0.continuation.resume() }
    }

    /// The kept draft as it was when the read began, handed over once `readGate` lets the read through: a slow store
    /// that read the row before a later change of it.
    func draft(for key: DraftKey) async throws(StoreFailure) -> DraftRead {
        let read = state.withLock { state -> DraftRead in
            guard let document = state.stored[key] else {
                return .none
            }
            guard let transaction = state.sending[key] else {
                return .saved(document)
            }
            return .sending(document, transaction)
        }
        await readGate?.pass()
        return read
    }

    /// Keeps the draft and the send it began, as `DraftStore` does.
    func markSending(_ document: RichDocument, as transaction: TransactionId, for key: DraftKey) async throws(DraftStoreFailure) {
        state.withLock { state in
            state.stored[key] = document
            state.sending[key] = transaction
        }
    }

    /// Records and forgets.
    func delete(_ key: DraftKey) async throws(StoreFailure) {
        state.withLock { state in
            state.deletes.append(key)
            state.stored[key] = nil
            state.sending[key] = nil
        }
    }

    /// Suspends until at least `count` saves happened, or until the test is cancelled (its time limit ran out), so
    /// a save that never comes ends in a failed expectation instead of a hung run.
    func untilSaved(_ count: Int) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let reached = state.withLock { state in
                    guard state.saves.count < count, !Task.isCancelled else {
                        return true
                    }
                    state.watchers.append(SaveWatcher(id: id, count: count, continuation: continuation))
                    return false
                }
                if reached {
                    continuation.resume()
                }
            }
        } onCancel: {
            let watcher = state.withLock { state -> SaveWatcher? in
                state.watchers.firstIndex { $0.id == id }.map { state.watchers.remove(at: $0) }
            }
            watcher?.continuation.resume()
        }
    }
}

/// What the recording drafts hold.
private struct RecordedDrafts {
    /// The drafts.
    var stored: [DraftKey: RichDocument]
    /// The transaction of the send each draft began, while it still holds what that send took.
    var sending: [DraftKey: TransactionId] = [:]
    /// Every save, in order.
    var saves: [RichDocument] = []
    /// Every delete, in order.
    var deletes: [DraftKey] = []
    /// Tests waiting for a number of saves.
    var watchers: [SaveWatcher] = []
}

/// A test waiting for a number of saves.
private struct SaveWatcher {
    /// Which wait this is, so its cancellation resumes it alone.
    let id: UUID
    /// The number awaited.
    let count: Int
    /// The test's continuation.
    let continuation: CheckedContinuation<Void, Never>
}

/// Suggestions from a fixed list, filtered by prefix, recording the thread each request ran on.
final class ListSuggestions: AutocompleteSource {
    /// The names offered.
    private let names: [String]
    /// Where each request waits before it answers (open unless the test holds the answers).
    private let gate: ClockFreeLatch
    /// Whether any request ran on the main thread.
    private let ranOnMain = Mutex(false)
    /// The number of requests.
    private let requests = Mutex(0)

    /// Suggestions of `names`, each request answered once `gate` is open (at once by default).
    init(names: [String], answeringAt gate: ClockFreeLatch = ListSuggestions.openGate()) {
        self.names = names
        self.gate = gate
    }

    /// A gate open from the start: requests answer at once.
    static func openGate() -> ClockFreeLatch {
        let gate = ClockFreeLatch()
        gate.open()
        return gate
    }

    /// Whether any request ran on the main thread.
    var anyRequestOnMain: Bool {
        ranOnMain.withLock { $0 }
    }

    /// The number of requests made.
    var requestCount: Int {
        requests.withLock { $0 }
    }

    /// Whether the calling thread is the main thread (read in a synchronous function, where Foundation allows it).
    nonisolated static func isOnMainThread() -> Bool {
        Thread.isMainThread
    }

    /// The names starting with the query, as user pills, at most `limit`, once the gate lets the request answer; a
    /// request cancelled at the gate answers nothing.
    @concurrent func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        let onMain = Self.isOnMainThread()
        ranOnMain.withLock { $0 = $0 || onMain }
        requests.withLock { $0 += 1 }
        guard case .opened = await gate.pass() else {
            return []
        }
        let lowered = query.text.lowercased()
        return names.lazy.filter { $0.lowercased().hasPrefix(lowered) }.prefix(limit).compactMap { name in
            (try? UserId("@\(name.lowercased()):example.org")).map {
                AutocompleteSuggestion(title: name, insertion: .pill(.user($0), displayText: name))
            }
        }
    }
}

/// A host recording what the composer asked of it.
@MainActor
final class RecordingComposerHost: ComposerHost {
    /// The message Up edits.
    var lastOwnMessage = EditableMessageLookup.none
    /// Actions performed.
    private(set) var actions: [SlashAction] = []
    /// Other requests by name.
    private(set) var requests: [String] = []
    /// The attachment chips of each send, in order.
    private(set) var sentAttachments: [[ComposerAttachment]] = []

    /// The message Up edits.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        lastOwnMessage
    }

    /// Records the action.
    func composer(_ composer: ComposerController, perform action: SlashAction) {
        actions.append(action)
    }

    /// Records the request.
    func composerReturnFocus(_ composer: ComposerController) {
        requests.append("returnFocus")
    }

    /// Records the request.
    func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        requests.append("moveFocus")
    }

    /// Records the request.
    func composer(_ composer: ComposerController, sendAsFile text: String) {
        requests.append("sendAsFile")
    }

    /// Records the request.
    func composerAttachmentsChanged(_ composer: ComposerController) {
        requests.append("attachments")
    }

    /// Records the request.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        requests.append("needsFullAccount")
    }

    /// The placement of each attachment send, in order.
    private(set) var attachmentPlacements: [MessagePlacement] = []
    /// A test may keep local recording unfinished while it sends the next message.
    var whenRecording: ((ComposerController) -> Void)?

    /// Records the attachments sent and where they go.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {
        sentAttachments.append(attachments)
        attachmentPlacements.append(placement)
        whenRecording?(composer)
    }

    /// The messages the composer asked to edit in place, in order.
    private(set) var editedInPlace: [EditableMessage] = []

    /// Records the message to edit in place.
    func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {
        editedInPlace.append(message)
    }
}

/// Prompts answering as scripted and recording what was asked.
@MainActor
final class ScriptedComposerPrompts: ComposerPrompting {
    /// The answer to yes-or-no questions.
    var answer = PromptAnswer.confirmed
    /// The answer to Add Link.
    var link = LinkAnswer.cancelled
    /// Questions asked.
    private(set) var asked: [String] = []

    /// Answers at once.
    func composerAsksToSendUnknownCommand(_ name: String, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        asked.append("unknown:\(name)")
        answer(self.answer)
    }

    /// Answers at once.
    func composerAsksToSendAsFile(byteCount: Int, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        asked.append("file:\(byteCount)")
        answer(self.answer)
    }

    /// Records the selection's text and answers with `link`, which cancels unless the test sets it.
    func composerAsksForLink(text: String, answer: @escaping @MainActor (LinkAnswer) -> Void) {
        asked.append("link:\(text)")
        answer(link)
    }
}

/// A composer controller over doubles, with the pieces a test inspects.
@MainActor
struct ComposerControllerFixture {
    /// The controller.
    let controller: ComposerController
    /// The sender.
    let sender: GatedSender
    /// The drafts.
    let drafts: RecordingDrafts
    /// The clocks the draft saves wait on and composing signals are measured with.
    let time: ManualTimeSource
    /// Where the autocomplete popup is recorded instead of ordered on screen.
    let surfaces = SurfaceRecorder()
    /// The host.
    let host = RecordingComposerHost()
    /// The prompts.
    let prompts = ScriptedComposerPrompts()

    /// A controller whose sends end with `failure` once `sendGate` opens (open by default), waiting for draft saves
    /// and measuring composing signals on `time`, for an account of `capabilities` (a full account's by default).
    init(
        failing failure: CommandSubmitFailure? = nil, sendGate: ComposerGate = ComposerGate(), openSends: Bool = true, drafts: RecordingDrafts = RecordingDrafts(),
        suggestions: any AutocompleteSource = ListSuggestions(names: []), time: ManualTimeSource = ManualTimeSource(),
        capabilities: LiveCapabilities = LiveCapabilities(.member), attention: AttentionReading = .observed, timeline: ThreadSelection = .main,
        fallback: any ThreadFallbackReading = RootThreadFallback()
    ) {
        if openSends {
            sendGate.open()
        }
        let sender = GatedSender(failing: failure, gate: sendGate)
        let model = ComposerModel(
            room: ComposerFixture.room, own: ComposerModelFixtures.me, timeline: timeline, sender: sender, fallback: fallback, capabilities: capabilities)
        controller = ComposerController(
            configuration: ComposerConfiguration(
                model: model, draftKey: ComposerFixture.draftKey, drafts: drafts, suggestions: suggestions, time: time.timeSource,
                presentation: .offscreen(surfaces), attention: attention))
        self.sender = sender
        self.drafts = drafts
        self.time = time
        controller.host = host
        controller.prompts = prompts
    }

    /// Waits until `count` draft saves wait for their delay, then moves the clock past it: every one of them wakes, and
    /// only the latest change's saves.
    func passDraftDelay(afterWaiting count: Int) async {
        await time.clock(of: .continuous).sleepers(atLeast: count)
        await time.advance(by: DraftSaveScheduler.delay)
    }

    /// Types `text` into the composer one committed character at a time; a newline is Option-Return.
    func type(_ text: String) {
        for character in text {
            if character == "\n" {
                controller.textView.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            } else {
                controller.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }

    /// Presses Return.
    func pressReturn() {
        controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Presses Backspace.
    func pressBackspace() {
        controller.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    }
}

/// A composing signal sink that keeps what it hears.
@MainActor
final class RecordingSignalSink: ComposingSignalSink {
    /// The signals heard, in order, with their room.
    private(set) var delivered: [RoomSignal] = []

    /// The idle deadlines heard, in order, with their room.
    private(set) var deadlines: [RoomDeadline] = []

    /// Keeps `signal`.
    func deliver(_ signal: ComposingSignal, in room: RoomId) {
        delivered.append(RoomSignal(room: room, signal: signal))
    }

    /// Keeps the deadline.
    func typed(in room: RoomId, by composer: any TypingComposer, stopsAt deadline: TypingStopDeadline) {
        deadlines.append(RoomDeadline(room: room, deadline: deadline))
    }
}

/// One idle deadline a composer reported and its room.
struct RoomDeadline: Equatable {
    /// The room.
    let room: RoomId
    /// When the room's idle stop falls due.
    let deadline: TypingStopDeadline
}

/// One composing signal and its room.
struct RoomSignal: Equatable {
    /// The room.
    let room: RoomId
    /// The signal.
    let signal: ComposingSignal
}

/// A process-signal sink that drops everything (the composer tests over a real inbox have no owner to wake).
struct ComposerSilentSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals ever arrive.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// A sealing key that is always available.
struct ComposerBenchKey: SealingKeyProvider {
    /// The key: 32 fixed bytes.
    private let key = try! SealingKey(SecretBytes(Array(repeating: 9, count: 32)))

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}
