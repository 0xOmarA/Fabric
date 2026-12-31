package import FabricCore
internal import FabricPresentation
package import FabricRichText
package import FabricStore
package import Foundation
internal import os

/// The window's drafts over `ui.sqlite` (ES 1.8.6 rule 8): text typed into a message box is never lost by showing
/// another conversation, closing the window, signing in again or the account going to the background part, even while
/// the file cannot be written.
///
/// A composer hands its text over (`hold(_:for:retryingOn:)`) at the moment it is let go, not only after its 2 s wait,
/// and every draft it saves goes through here. The keeper holds each draft in memory until the file has it: a
/// composer made again for the same conversation reads the held text first, so a save still in flight or one that
/// failed never shows an empty box. A save that fails is tried again at a growing pace (2 s, doubling to a minute)
/// on the clock of the composer that handed it, always with the newest text, until it is saved, replaced, sent or
/// deleted; the composer showing it says the draft is not saved (`.unsaved`), and hears when it is (`whenSaved`).
/// Quit asks before it lets go of a draft that still could not be saved (`unsavedCount`, `saveHeld()`).
///
/// ```swift
/// let drafts = DraftKeeper(store: process.drafts)
/// composer.keepDraftNow()                      // the composer's text is held and saved, whatever happens to it
/// if case .unsaved(let text) = try await drafts.draft(for: key).read { … }
/// ```
@MainActor
package final class DraftKeeper: DraftStoring {
    /// The file.
    private let store: any DraftStoring
    /// The drafts the file does not have yet, newest text of each key.
    private var held: [TimelineKey: HeldDraft] = [:]
    /// The keys whose last save failed.
    private var failing: Set<TimelineKey> = []
    /// The keys a retry loop runs for.
    private var retrying: Set<TimelineKey> = []
    /// Who waits for a key's draft to be saved.
    private var waiters: [TimelineKey: [@MainActor () -> Void]] = [:]
    /// The number of the latest hand-over.
    private var generation: UInt64 = 0
    /// Reuse the sidebar's unsent replies and a bounded set of recent room drafts.
    /// The same invalidations protect both from a send, deletion or account change.
    private var listedDrafts: [TimelineKey: DraftListing] = [:]
    /// File selections held in memory under the same keys as their draft text.
    private var selections: [TimelineKey: DraftFiles] = [:]
    /// File access never goes to disk. Keep a separate selection only while
    /// its note is set aside in this exact account and conversation.
    private typealias HeldFiles = (message: EarlierMessage, files: DraftFiles)
    private var earlierFiles: [TimelineKey: [HeldFiles]] = [:]
    /// Pending removals that a concurrent draft listing must take into account.
    private var removalsInFlight = 0
    /// The retry loops, made with the first hand-over's activity.
    private var tasks: ModelTasks?
    /// Who hears that a draft changed, by the number `observeChanges` gave.
    private var observers: [Int: @MainActor () -> Void] = [:]
    /// The number of the latest observer.
    private var observerCount = 0
    /// The wall clock in Unix milliseconds, which stamps a held draft.
    private let now: @Sendable () -> Int64

    /// The first wait before a failed save is tried again.
    package static let firstRetry = Duration.seconds(2)
    /// The longest wait between two tries.
    package static let longestRetry = Duration.seconds(60)

    /// A keeper over `store`, the drafts file, stamping held drafts with `now`.
    package init(store: any DraftStoring, now: @escaping @Sendable () -> Int64 = DraftStore.wallClock) {
        self.store = store
        self.now = now
    }

    /// Calls `body` whenever a draft is held, saved, sent or deleted, until `stopObserving` with the number returned.
    package func observeChanges(_ body: @escaping @MainActor () -> Void) -> Int {
        observerCount += 1
        observers[observerCount] = body
        return observerCount
    }

    /// Stops calling the observer numbered `observer`.
    package func stopObserving(_ observer: Int) {
        observers[observer] = nil
    }

    /// Tells every observer a draft changed.
    private func changed() {
        for observer in observers.values {
            observer()
        }
    }

    /// The file's drafts of `account` with the drafts held here in place of what it has for their keys, the most recently
    /// saved first; a held empty draft is one being deleted.
    nonisolated package func drafts(of account: AccountKey) async throws(StoreFailure) -> [DraftListing] {
        let revision = await generation
        let stored = try await store.drafts(of: account)
        return await merged(stored, of: account, revision: revision)
    }

    /// `stored` with the held drafts of `account` over it.
    private func merged(_ stored: [DraftListing], of account: AccountKey, revision: UInt64) -> [DraftListing] {
        let mine = held.filter { $0.key.account == account }
        var listed = stored.filter { mine[$0.key] == nil }
        // A database snapshot predating a save, send or deletion cannot put that text back.
        if generation == revision, removalsInFlight == 0 {
            listedDrafts = listedDrafts.filter { $0.key.account != account }
            var budget = RoomBudget()
            for draft in listed {
                if draft.key.thread == .main && !budget.reserve(draft) { continue }
                listedDrafts[draft.key] = draft
            }
        }
        for (key, kept) in mine where !kept.isEmpty {
            listed.append(DraftListing(key: key, document: kept.document, savedAt: kept.savedAt, position: kept.position))
        }
        return includingFiles(listed, of: account).sorted { $0.savedAt > $1.savedAt }
    }

    /// Returns the current selection object so callers can verify it has not been replaced.
    package func files(for key: TimelineKey) -> DraftFiles? { selections[key] }

    /// Hand off the selection on a change, never on deinit. An old editor can
    /// outlive the one that resumed, removed or sent its attachments.
    package func keepFiles(_ items: [ComposerAttachment], for key: TimelineKey) {
        guard !items.isEmpty || selections[key] != nil else { return }
        selections[key] = items.isEmpty ? nil : DraftFiles(items, selectedAt: now())
        changed()
    }

    /// Keep one selection with its exact draft. New text can go above it,
    /// but never replace its access with a different selection.
    func keepEarlierFiles(_ message: EarlierMessage, for key: TimelineKey) -> Bool {
        if earlierFiles[key]?.contains(where: { message.count > $0.message.count && message.includes($0.message) }) == true {
            return selections[key] == nil
        }
        if let files = selections[key] { earlierFiles[key] = [(message, files)] }
        else { earlierFiles[key] = nil }
        return true
    }

    func files(for message: EarlierMessage, in key: TimelineKey) -> DraftFiles? {
        earlierFiles[key]?.first(where: { $0.message == message })?.files
    }

    /// Move only the chosen draft's live file access to the editor. The others stay with the
    /// same entries even when captions or file names are identical. No paths are persisted.
    func chooseFiles(at index: Int, from earlier: EarlierMessage, settingAside current: DraftFiles?,
                     in remaining: EarlierMessage?, for key: TimelineKey) -> DraftFiles? {
        let files = filesForEntry(index, in: earlier, for: key)
        removeEntries([index], in: earlier, for: key)
        if let current, let remaining { earlierFiles[key, default: []].append((remaining, current)) }
        selections[key] = nil
        return files
    }

    private func filesForEntry(_ index: Int, in earlier: EarlierMessage, for key: TimelineKey) -> DraftFiles? {
        earlierFiles[key]?.first { kept in
            earlier.count - kept.message.count == index && earlier.includes(kept.message)
        }?.files
    }

    /// An entry is identified by the unchanged run of messages from it to the oldest.
    /// Removing a message shortens the runs above it, whether it was opened or discarded.
    private func removeEntries(_ offsets: IndexSet, in earlier: EarlierMessage, for key: TimelineKey) {
        var pending: [HeldFiles] = []
        for kept in earlierFiles[key] ?? [] where earlier.includes(kept.message) {
            let start = earlier.count - kept.message.count
            guard !offsets.contains(start) else { continue }
            let local = IndexSet(offsets.compactMap { $0 > start ? $0 - start : nil })
            if let message = kept.message.removing(local) { pending.append((message, kept.files)) }
        }
        earlierFiles[key] = pending.isEmpty ? nil : pending
    }

    /// End the earlier selection's ownership before a new message can
    /// be sent or handed off, including in the same event as Set Aside.
    func writingSeparately(from message: EarlierMessage, in key: TimelineKey) {
        guard let selected = selections[key], selected === files(for: message, in: key) else { return }
        selections[key] = nil
    }

    /// Once the quick message is gone, its predecessor owns the draft list again.
    func reinstateFiles(for message: EarlierMessage, in key: TimelineKey) {
        guard let files = files(for: message, in: key), selections[key] == nil else { return }
        selections[key] = files
    }

    /// Joins files to text and includes file-only drafts using their selection time.
    private func includingFiles(_ text: [DraftListing], of account: AccountKey, threadsOnly: Bool = false) -> [DraftListing] {
        guard !selections.isEmpty else { return text }
        var pending = selections.filter { $0.key.account == account && (!threadsOnly || $0.key.thread != .main) }
        var result = text.map { draft in
            guard let files = pending.removeValue(forKey: draft.key) else { return draft }
            // Recreating file reminders after launch is not a new selection.
            let savedAt = files.items.allSatisfy(\.needsFile) ? draft.savedAt : max(draft.savedAt, files.selectedAt)
            var entry = DraftListing(key: draft.key, document: draft.document, savedAt: savedAt, position: draft.position)
            entry.files = files
            return entry
        }
        for (key, files) in pending {
            var entry = DraftListing(key: key, document: .empty, savedAt: files.selectedAt)
            entry.files = files
            result.append(entry)
        }
        return result
    }

    /// One local read for an impending account switch. A save, send, deletion
    /// or account departure invalidates it before the new editor is attached.
    package struct Opening {
        fileprivate let key: TimelineKey
        fileprivate let value: PositionedDraftRead
        fileprivate let generation: UInt64
    }

    package func opening(for key: TimelineKey) async -> Opening? {
        let started = generation
        guard removalsInFlight == 0, let value = try? await draft(for: key), generation == started else { return nil }
        return Opening(key: key, value: value, generation: started)
    }

    func current(_ opening: Opening, for key: TimelineKey) -> PositionedDraftRead? {
        guard key == opening.key, generation == opening.generation, removalsInFlight == 0 else { return nil }
        return opening.value
    }

    /// The same unsent draft the card shows, if known without a disk read. A missing
    /// entry follows the usual asynchronous recovery path, including any pending send.
    func listedDraft(for key: TimelineKey) -> PositionedDraftRead? {
        if let kept = held[key] {
            guard !kept.isEmpty else { return nil }
            return (failing.contains(key) ? .unsaved(kept.document) : .saved(kept.document), kept.position)
        }
        guard let draft = listedDrafts[key] else { return nil }
        return (.saved(draft.document), draft.position)
    }

    /// The in-memory part of the sidebar's last read, including a hand-off made in this turn.
    package func replies(of account: AccountKey) -> [TimelineKey: DraftListing] {
        var result = listedDrafts.filter { $0.key.account == account && $0.key.thread != .main }
        for (key, draft) in held where key.account == account && !draft.isEmpty {
            guard case .thread = key.thread else { continue }
            result[key] = DraftListing(key: key, document: draft.document, savedAt: draft.savedAt, position: draft.position)
        }
        guard !selections.isEmpty else { return result }
        let listed = includingFiles(Array(result.values), of: account, threadsOnly: true)
        return Dictionary(uniqueKeysWithValues: listed.map { ($0.key, $0) })
    }

    /// Releases this account’s in-memory drafts when its session ends.
    package func forgetSessionDrafts(of account: AccountKey) {
        generation &+= 1
        selections = selections.filter { $0.key.account != account }
        earlierFiles = earlierFiles.filter { $0.key.account != account }
        listedDrafts = listedDrafts.filter { $0.key.account != account }
    }

    /// Invalidates outstanding reads and clears the held copy before removing the stored draft.
    private func beginRemoval(_ key: TimelineKey) {
        generation &+= 1
        removalsInFlight += 1
        listedDrafts[key] = nil
        held[key] = nil
        failing.remove(key)
    }

    /// Invalidates reads made during deletion and notifies the lists to refresh.
    private func finishRemoval() {
        generation &+= 1
        removalsInFlight -= 1
        changed()
    }

    /// The rooms of `account` with a draft: the file's, with the drafts held here, which the file may not have yet, in
    /// place of what it has for their keys; a held empty draft is one being deleted (C-241).
    nonisolated package func roomsWithDrafts(of account: AccountKey) async throws(StoreFailure) -> Set<RoomId> {
        var rooms = try await store.roomsWithDrafts(of: account)
        let held = await heldRooms(of: account)
        rooms.subtract(held.emptied)
        rooms.formUnion(held.kept)
        return rooms
    }

    /// The rooms of `account`'s held drafts: those with words, and those whose held draft is empty.
    private func heldRooms(of account: AccountKey) -> (kept: Set<RoomId>, emptied: Set<RoomId>) {
        let mine = held.filter { $0.key.account == account }
        var rooms = Set(mine.filter { !$0.value.isEmpty }.map(\.key.room))
        rooms.formUnion(selections.keys.filter { $0.account == account }.map(\.room))
        return (rooms, Set(mine.filter { $0.value.isEmpty }.map(\.key.room)))
    }

    /// How many drafts are held that the file does not have (those still saving and those whose save failed).
    package var unsavedCount: Int {
        held.count
    }

    /// Saves `document` as the draft of `key`, holding it in memory until the file has it; a failed save keeps it held
    /// and throws, and the caller hands it over (`hold`) to be tried again.
    @MainActor package func save(_ document: RichDocument, position: DraftEditingPosition? = nil, for key: TimelineKey) async throws(DraftStoreFailure) {
        let number = record(document, position: position, for: key)
        do {
            try await store.save(document, position: position, for: key)
        } catch {
            if held[key]?.generation == number {
                failing.insert(key)
            }
            throw error
        }
        saved(key, number)
    }

    /// The held draft of `key` when there is one (`.unsaved` while its save failed), otherwise the file's.
    @MainActor package func draft(for key: TimelineKey) async throws(StoreFailure) -> PositionedDraftRead {
        if let kept = held[key] {
            guard !kept.isEmpty else {
                return (.none, nil)
            }
            return (failing.contains(key) ? .unsaved(kept.document) : .saved(kept.document), kept.position)
        }
        return try await store.draft(for: key)
    }

    /// The text of `key` is being sent under `transaction`: it is no longer held (the send owns it), and the file records
    /// it with the send.
    @MainActor package func markSending(_ document: RichDocument, position: DraftEditingPosition? = nil, as transaction: TransactionId, for key: TimelineKey) async throws(DraftStoreFailure) {
        beginRemoval(key)
        defer { finishRemoval() }
        try await store.markSending(document, position: position, as: transaction, for: key)
        fireWaiters(of: key)
    }

    /// One card for each message. The first card is the saved editor. The rest have no
    /// independent timestamps and must never inherit that editor's file selection.
    package func message(_ offset: Int, in draft: DraftListing) -> DraftListing? {
        if offset == 0 { return draft }
        guard let earlier = draft.position?.earlier, let item = earlier.entry(at: offset - 1) else { return nil }
        var result = DraftListing(key: draft.key, document: item.document, savedAt: draft.savedAt, position: item.position)
        result.files = filesForEntry(offset - 1, in: earlier, for: draft.key)
        return result
    }

    /// Apply the whole selection in one save per conversation. Never delete an
    /// unselected message by saving a different intermediate version over it.
    package func discard(_ draft: DraftListing, offsets: IndexSet = [0]) async throws {
        let key = draft.key
        guard !offsets.isEmpty, (offsets.last ?? 0) <= draft.earlierCount else { return }
        let older = IndexSet(offsets.compactMap { $0 == 0 ? nil : $0 - 1 })
        let earlier = draft.position?.earlier
        let remaining = earlier?.removing(older)
        if let earlier { removeEntries(older, in: earlier, for: key) }
        if !offsets.contains(0) {
            try await save(draft.document, position: draft.position?.keeping(remaining), for: key)
        } else if let remaining {
            guard let previous = remaining.read() else { return }
            selections[key] = files(for: remaining, in: key)
            try await save(previous.document, position: previous.position, for: key)
        } else {
            selections[key] = nil
            try await delete(key)
        }
    }

    /// Drops the held draft of `key` and deletes the file's.
    @MainActor package func delete(_ key: TimelineKey) async throws(StoreFailure) {
        earlierFiles[key] = nil
        beginRemoval(key)
        defer { finishRemoval() }
        try await store.delete(key)
        fireWaiters(of: key)
    }

    /// Holds `document` as the draft of `key` and saves it at once; a save that fails is tried again on `time`'s clock.
    package func hold(_ document: RichDocument, position: DraftEditingPosition? = nil, for key: TimelineKey, retryingOn time: TimeSource) {
        _ = record(document, position: position, for: key)
        guard !retrying.contains(key) else {
            return
        }
        retrying.insert(key)
        let clock = OpenedClock.continuous(of: time)
        let tasks = self.tasks ?? ModelTasks(taskActivity: time.activity)
        self.tasks = tasks
        tasks.spawn { [weak self] in
            await self?.saveUntilKept(key, clock: clock)
        }
    }

    /// Calls `body` once `key`'s draft is saved or dropped; at once when none is held.
    package func whenSaved(_ key: TimelineKey, _ body: @escaping @MainActor () -> Void) {
        guard held[key] != nil else {
            body()
            return
        }
        waiters[key, default: []].append(body)
    }

    /// Tries every held draft once more now (Quit) and identifies the drafts the file still lacks.
    package func saveHeld() async -> Set<TimelineKey> {
        for (key, kept) in held {
            do {
                try await store.save(kept.document, position: kept.position, for: key)
                saved(key, kept.generation)
            } catch {
                failing.insert(key)
                Log.ui.error("a held draft could not be saved at quit: \(cases: error)")
            }
        }
        return Set(held.keys)
    }

    /// Holds `document` for `key` as the newest hand-over, returning its number.
    private func record(_ document: RichDocument, position: DraftEditingPosition?, for key: TimelineKey) -> UInt64 {
        generation &+= 1
        listedDrafts[key] = nil
        if let kept = earlierFiles[key] {
            let pending = kept.filter { item in
                guard position?.earlier?.includes(item.message) == true else { return selections[key] === item.files }
                if selections[key] === item.files { selections[key] = nil }
                return true
            }
            earlierFiles[key] = pending.isEmpty ? nil : pending
        }
        held[key] = HeldDraft(document: document, position: position, generation: generation, savedAt: now())
        changed()
        return generation
    }

    /// Keep at most one sidebar page of room drafts, within the previous
    /// allowance for five maximum-size messages and their editing state.
    /// A new save counts at full size until the sidebar reads its byte count.
    @MainActor private struct RoomBudget {
        var remaining = WarmTimelines.rooms * 2 * ComposerLimits.draftCap
        var slots = RoomListModel.pageRows

        mutating func reserve(_ draft: DraftListing) -> Bool {
            let cost = draft.storedBytes ?? (2 * ComposerLimits.draftCap)
            guard slots > 0, cost <= remaining else { return false }
            slots -= 1
            remaining -= cost
            return true
        }
    }

    /// The file has hand-over `number` of `key`: it is no longer held unless newer text arrived meanwhile.
    private func saved(_ key: TimelineKey, _ number: UInt64) {
        guard let current = held[key], current.generation == number else {
            return
        }
        generation &+= 1
        if !current.isEmpty {
            let draft = DraftListing(key: key, document: current.document, savedAt: current.savedAt, position: current.position)
            if key.thread == .main {
                var budget = RoomBudget()
                _ = budget.reserve(draft)
                let rooms = listedDrafts.values.filter { $0.key.account == key.account && $0.key.thread == .main }
                for previous in rooms.sorted(by: { $0.savedAt > $1.savedAt }) where !budget.reserve(previous) {
                    listedDrafts[previous.key] = nil
                }
            }
            listedDrafts[key] = draft
        }
        held[key] = nil
        failing.remove(key)
        fireWaiters(of: key)
        changed()
    }

    /// Calls and forgets the waiters of `key`.
    private func fireWaiters(of key: TimelineKey) {
        for waiter in waiters.removeValue(forKey: key) ?? [] {
            waiter()
        }
    }

    /// Saves the newest held text of `key` until the file has it or it is no longer held, waiting a growing pause after
    /// each failure.
    private func saveUntilKept(_ key: TimelineKey, clock: OpenedClock) async {
        defer {
            retrying.remove(key)
        }
        var pause = Self.firstRetry
        if failing.contains(key) {
            guard await wait(pause, on: clock) else {
                return
            }
        }
        while let kept = held[key] {
            do {
                try await store.save(kept.document, position: kept.position, for: key)
                saved(key, kept.generation)
                continue
            } catch {
                failing.insert(key)
                Log.ui.error("a draft could not be saved; it is kept and tried again: \(cases: error)")
            }
            guard await wait(pause, on: clock) else {
                return
            }
            pause = min(pause * 2, Self.longestRetry)
        }
    }

    /// Waits `pause`; false when the wait was cancelled (the keeper went).
    private func wait(_ pause: Duration, on clock: OpenedClock) async -> Bool {
        do throws(CancellationError) {
            try await clock.sleep(for: pause)
            return true
        } catch {
            return false
        }
    }
}

/// One draft the file does not have yet.
private struct HeldDraft {
    var isEmpty: Bool { document.blocks.isEmpty && position?.hasContent != true }
    /// The newest text.
    let document: RichDocument
    let position: DraftEditingPosition?
    /// The hand-over it came with.
    let generation: UInt64
    /// When it was handed over, in Unix milliseconds.
    let savedAt: Int64
}
