internal import AppKit
internal import FabricAccount
package import FabricCore
internal import FabricE2EE
internal import FabricMedia
internal import FabricPresentation
internal import FabricStore
internal import FabricSync
internal import FabricUI
internal import os

/// The shown account's media in the window (ES 1.5, 1.8.1, 1.8.5): a media row opens its original in Quick Look or a
/// player window, a room's gallery lists its files, and the composer's attachment chips and long pasted text are sent
/// as media messages.
///
/// Opening goes through FabricUI's `MediaViewing` (the original fetched at user priority past the automatic limits,
/// a local file only, C92), whose windows belong to the account and close when it leaves; in-process tests keep those
/// windows off screen, made and counted but never ordered front.
extension MainWindowController {
    /// Opens `item` of `timeline`'s account: an image or a video in Fabric's media viewer inside the window (DESIGN.md
    /// C71), a sticker nowhere (a click on it only selects nothing, as on any message), and audio and other files in their
    /// viewer as before; a failure tells the user why nothing opened. A file whose account left while it was fetched opens
    /// nothing and says nothing.
    func openMedia(_ item: MediaItem, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        switch item.kind {
        case .sticker:
            return
        case .image, .video:
            openViewer(item, in: timeline)
            return
        case .audio, .file:
            break
        }
        let entry = GalleryEntry(item)
        askBeforeOpening([entry]) { [weak self] in self?.showMedia(entry, in: timeline) }
    }

    /// Asks first when one of `entries` is a file macOS would run, install or mount, or one whose declared type differs
    /// from its name's (`GalleryEntry.warning`, hostile-input audit A5), and calls `open` only once the person confirmed;
    /// opens at once otherwise. Quick Look's Open With would hand such a file to the app that runs it.
    func askBeforeOpening(_ entries: [GalleryEntry], then open: @escaping @MainActor () -> Void) {
        guard let warned = entries.first(where: { $0.warning != nil }), let warning = warned.warning else {
            open()
            return
        }
        guard let ui = session?.ui else {
            return
        }
        statistics.openQuestions += 1
        ui.confirm(AppCopy.openReceivedFileQuestion(warned.saveName, warning), on: window) { answer in
            if answer == .confirmed {
                open()
            }
        }
    }

    /// Shows `entry` of `timeline`'s account in its viewer, as `openMedia` decided.
    private func showMedia(_ entry: GalleryEntry, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        statistics.mediaOpens += 1
        let viewing = session.viewing
        session.ui.spawn { [weak self] ui in
            switch await viewing.open(entry) {
            case .shown:
                self?.statistics.mediaFilesOpened += 1
            case .failed(let failure):
                self?.mediaOpenFailed(failure, in: ui) { [weak self] in self?.showMedia(entry, in: timeline) }
            case .closed:
                break
            }
        }
    }

    /// Quick Look over `items` of the shown account from the one at `index` (DESIGN.md 3.6.2, 3.6.5: the Files tab's
    /// files, Recent Photos' photos), ← and → stepping through them; each original is fetched as `openMedia` fetches
    /// one. The window is one of the account's and closes when it leaves. In-process tests keep the window off screen:
    /// there the original of the file chosen is fetched and closed.
    func openQuickLook(_ items: [MediaItem], at index: Int, account: AccountKey) {
        openQuickLook(items.map(GalleryEntry.init), at: index, account: account)
    }

    /// Copy Image (the Files tab's media menu, DESIGN.md 3.26.3): the picture of `entry` of `account` on the window's
    /// pasteboard, its original fetched as opening it fetches it (decrypted for an encrypted room into the private
    /// folder, which the opened file is closed and deleted from at once); a fetch that fails is said. The picture is
    /// decoded through `ImageDecoder.decodeOriginal` (hostile-input audit B5): at most `ReceivedMediaBounds.originalPixels`
    /// pixels, a larger one scaled down to them, and one past the decode cap is not copied and is said; bytes that are
    /// no picture Fabric can read are said as a picture not copied, never as a file not opened.
    func copyImage(_ entry: GalleryEntry, account: AccountKey) {
        guard let session, session.surface.key == account, entry.kind == .image else {
            return
        }
        let opener = session.mediaOpener
        session.ui.spawn { [weak self] ui in
            let file: OpenedFile
            do throws(MediaOpenFailure) {
                file = try await opener.open(entry)
            } catch {
                self?.mediaOpenFailed(error, in: ui) { [weak self] in self?.copyImage(entry, account: account) }
                return
            }
            defer { file.close() }
            let picture: CGImage
            do throws(MediaFailure) {
                picture = try await ImageDecoder.decodeOriginal(file.plaintext.imageInput)
            } catch {
                Log.media.notice("a picture was not copied: \(cases: error)")
                if case .unsupportedFormat = error {
                    ui.inform(AppCopy.imageNotCopied, on: self?.window)
                } else {
                    ui.inform(MediaOpenFailure.copyExplanation(of: error), on: self?.window)
                }
                return
            }
            guard let self else {
                return
            }
            self.pane.pasteboard.clearContents()
            self.pane.pasteboard.writeObjects([NSImage(cgImage: picture, size: .zero)])
        }
    }

    /// Quick Look over `entries` from the one at `index`: the Files tab's items in their shown order (DESIGN.md 3.26.1),
    /// opened as a photo group's are.
    func openQuickLook(_ entries: [GalleryEntry], at index: Int, account: AccountKey) {
        guard entries.indices.contains(index) else {
            return
        }
        askBeforeOpening(entries) { [weak self] in self?.showQuickLook(entries, at: index, account: account) }
    }

    /// Shows Quick Look over `entries` from the one at `index`, as `openQuickLook` decided.
    private func showQuickLook(_ entries: [GalleryEntry], at index: Int, account: AccountKey) {
        guard let session, session.surface.key == account, let series = QuickLookSeries(entries: entries, index: index) else {
            return
        }
        statistics.quickLookSeries.append(series)
        let opener = session.mediaOpener
        let ui = session.ui
        let shown = PresentationSlot()
        let controller = QuickLookSeriesWindowController(series: series, clock: parts.clock) { entry in
            do throws(MediaOpenFailure) {
                return .success(try await opener.openToView(entry))
            } catch {
                return .failure(error)
            }
        } onOpened: { [weak self] in
            self?.statistics.mediaFilesOpened += 1
        } onFailure: { [weak self] failure in
            self?.statistics.mediaOpenFailures += 1
            Log.media.notice("a document preview did not open: \(cases: failure)")
        } onRetry: { [weak self] in
            self?.statistics.mediaRetries += 1
        } onClose: { [weak self] closed in
            self?.quickLooks.removeAll { $0 === closed }
            shown.presentation?.end()
        }
        guard let controller else {
            return
        }
        shown.presentation = ui.open(controller, as: .mediaViewers)
        guard shown.presentation != nil else {
            controller.window?.close()
            return
        }
        quickLooks.append(controller)
    }

    /// Sends `files` to the composer's room, which may differ from the last room open behind Threads, one media
    /// message each, in order, each under its planned transaction, placed as the composer's `placement` says (its
    /// thread, or the reply being written); a file that could not be sent tells the user why. Each file whose send is
    /// never recorded (no room shown, not staged, or not recorded) is handed to `unrecorded`.
    func sendFiles(
        _ files: [PlannedFileSend], in room: RoomId, placement: MessagePlacement, for account: AccountKey? = nil,
        finished: @escaping @MainActor () -> Void = {},
        unrecorded: @escaping @MainActor (TransactionId) -> Void
    ) {
        // Recording may outlive the pane that handed off the composer. A later batch
        // must stay with the account that sent it, even if the user has switched.
        var owner = session
        if let account, owner?.surface.key != account {
            owner = openedSessions().first { $0.surface.key == account }
        }
        guard let session = owner, session.ui.isLive else {
            files.forEach { unrecorded($0.transaction) }
            finished()
            return
        }
        session.ui.record({ [self] in
            await recordFiles(files, in: room, placement: placement, from: session, unrecorded: unrecorded)
            finished()
        }, then: { _, _ in })
    }

    /// Prepare and durably enqueue each file. The account's send queue owns the transfer from there.
    func recordFiles(
        _ files: [PlannedFileSend], in room: RoomId, placement: MessagePlacement, from session: AccountSession,
        unrecorded: @MainActor (TransactionId) -> Void
    ) async {
        let sends = session.mediaSends
        let pictures = session.mediaInterest.kept
        for planned in files {
            let transaction = planned.transaction
            let outcome = await sends.send(planned.file, in: room, placement: placement, caption: .none, transaction: transaction) { picture in
                pictures.keepUpload(picture, for: transaction)
            }
            switch outcome {
            case .sent:
                statistics.filesSent += 1
            case .notPrepared(let failure):
                unrecorded(transaction)
                session.ui.inform(AppCopy.fileNotSent(failure), on: window)
            case .notRecorded:
                pictures.dropUpload(for: transaction)
                unrecorded(transaction)
                session.ui.inform(AppCopy.fileNotRecorded, on: window)
            }
        }
    }

    /// Send as File (DESIGN 3.12.3): sends `file` to the room of `timeline`, placed as the unsent message `transaction`
    /// was (its thread, or the message it answers), and drops that message only once the file's send is recorded; a
    /// file that could not be staged or recorded tells the user why and leaves the message, with its Try Again and
    /// Delete Message, where it was.
    ///
    /// It sends one file per message, in this run and after a relaunch: the file's send carries a transaction ID made
    /// from the message's (`fileTransaction(replacing:)`), so whether it was recorded is read from the account's stored
    /// state, not remembered. While a Send as File of the message runs, another one is ignored; once the file of the
    /// message is recorded (on its way, sent, or refused by the server), Send as File sends nothing more and only removes
    /// the message again. A message that cannot be removed is said each time; one whose stored state cannot be read is
    /// said too, and nothing is sent.
    ///
    /// The file is an upload of the card whose row the user chose Send as File in (DESIGN.md 3.11.8: "sent from this
    /// card"): noted on that card's timeline before it is sent, it shows in that card's upload pill, the thread card's
    /// for a message of a thread (one the conversation's box sent with Reply in Thread included, whose row shows only
    /// there); a file never recorded has its note dropped again.
    func sendAsFile(_ file: FileToSend, placement: MessagePlacement, replacing transaction: TransactionId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            // The message's account is not the one shown any more (the window switched accounts, or signed it out while
            // the row was open): nothing is sent, and the user is told why rather than left with a click that did nothing.
            statistics.sendsAsFileWithoutAccount += 1
            parts.prompts.inform(AppCopy.sendAsFileAccountNotShown, on: window)
            return
        }
        guard sendingAsFile.insert(transaction).inserted else {
            statistics.repeatedSendsAsFile += 1
            return
        }
        let sends = session.mediaSends
        let drop = dropReplacedMessage
        let fileTransaction = Self.fileTransaction(replacing: transaction)
        let recorded = RecordedFileSend(echoes: session.surface.echoes, readers: session.surface.readers)
        let ui = session.ui
        let card = cardTimeline(showing: timeline)
        card?.noteCardUploads([fileTransaction])
        tasks.spawn { [weak self, weak session, weak card] in
            defer { self?.sendingAsFile.remove(transaction) }
            let ending: SendAsFileEnding =
                switch await recorded.state(of: fileTransaction, in: timeline.room) {
                case .recorded: .alreadyRecorded
                case .notRecorded: SendAsFileEnding(await sends.send(file, in: timeline.room, placement: placement, caption: .none, transaction: fileTransaction))
                case .unreadable: .unreadable
                }
            switch ending {
            case .alreadyRecorded: self?.statistics.repeatedSendsAsFile += 1
            case .sent: self?.statistics.filesSent += 1
            case .notPrepared, .notRecorded, .unreadable: break
            }
            guard ending.fileRecorded else {
                // Every ending without a recorded file (not prepared, not recorded, its state unreadable) drops the
                // card's note of the upload, which no send's record will ever end, and says why.
                card?.forgetCardUploads([fileTransaction])
                if let refusal = ending.refusal {
                    ui.inform(refusal, on: self?.window)
                }
                return
            }
            guard let session else {
                return
            }
            do {
                try await drop(session, transaction, timeline.room)
            } catch {
                Log.ui.error("a message sent as a file could not be dropped: \(cases: error)")
                ui.inform(AppCopy.replacedMessageNotDropped, on: self?.window)
            }
        }
    }

    /// The timeline model of the card showing `key`: the conversation's or the thread card's; `nil` when neither shows it.
    func cardTimeline(showing key: TimelineKey) -> TimelineModel? {
        [timeline.model, threadCard.timeline.model].lazy.compactMap(\.self).first { $0.key == key }
    }

    /// The transaction ID of the file Send as File sends for the unsent message `transaction`: the message's own with
    /// "-file" after it, longer than any ID Fabric generates, so it never names another send and is the same in every
    /// run.
    nonisolated package static func fileTransaction(replacing transaction: TransactionId) -> TransactionId {
        (try? TransactionId(transaction.rawValue + "-file")) ?? .generate()
    }

    /// Tells the user, for the account of `ui`, why a file did not open.
    func mediaOpenFailed(_ failure: MediaOpenFailure, in ui: AccountUIScope, retry: (@MainActor () -> Void)? = nil) {
        statistics.mediaOpenFailures += 1
        Log.media.notice("a file did not open: \(cases: failure)")
        guard failure.mayHelpToRetry, let retry else {
            ui.inform(failure.explanation, on: window)
            return
        }
        // A failure that may help to retry is said with Try Again, which runs the same action again (a picture says its
        // failure in the media viewer instead).
        ui.informRetrying(failure.explanation, on: window) { [weak self] answer in
            guard case .tryAgain = answer else {
                return
            }
            self?.statistics.mediaRetries += 1
            retry()
        }
    }
}

/// Whether the file a Send as File sends under one transaction ID was recorded before: among the account's outgoing items
/// (this process's submissions, the inbox and the store's rows), or linked by the store to the event it became.
nonisolated struct RecordedFileSend: Sendable {
    /// The account's outgoing items.
    let echoes: any EchoSource
    /// The account's store.
    let readers: ReaderPool

    /// What the stored state says of `transaction` in `room`.
    func state(of transaction: TransactionId, in room: RoomId) async -> RecordedFileState {
        do throws(StoreFailure) {
            if try await echoes.echoes(in: room).contains(where: { $0.transaction == transaction }) {
                return .recorded
            }
            let linked = try await readers.read { snapshot throws(StoreFailure) -> Bool in
                try !snapshot.query(PlacedTransactionQuery.byTransaction, transaction.rawValue).isEmpty
            }.value
            return linked ? .recorded : .notRecorded
        } catch {
            Log.ui.error("whether a file was sent for a message could not be read: \(cases: error)")
            return .unreadable
        }
    }
}

/// The same reading answers whether a draft's send was recorded (ES 1.8.6 rule 8).
extension RecordedFileSend: SentTransactionReading {
    /// `state(of:in:)` as the composer reads it (`sentState`).
    func sentState(of transaction: TransactionId, in room: RoomId) async -> SentTransactionState {
        let recorded: RecordedFileState = await state(of: transaction, in: room)
        return switch recorded {
        case .recorded: .recorded
        case .notRecorded: .notRecorded
        case .unreadable: .unknown
        }
    }
}

/// How a Send as File run ended: its file recorded before (the run sent nothing) or now, or never recorded: not prepared,
/// not recorded, or its stored state unreadable. Only a recorded file drops the message it replaces and keeps the card's
/// note of its upload; every other ending drops the note and tells the user `refusal`.
nonisolated enum SendAsFileEnding: Sendable, Equatable {
    /// The file was recorded by an earlier run.
    case alreadyRecorded
    /// The file's send was recorded now.
    case sent
    /// The file could not be staged.
    case notPrepared(MediaPreparationFailure)
    /// The staged file's send could not be recorded.
    case notRecorded
    /// Whether the file was recorded could not be read.
    case unreadable

    /// The ending of a send this run made.
    init(_ outcome: MediaSendOutcome) {
        switch outcome {
        case .sent: self = .sent
        case .notPrepared(let failure): self = .notPrepared(failure)
        case .notRecorded: self = .notRecorded
        }
    }

    /// Whether the file is recorded, so the message it replaces goes and the card's upload note stays until the
    /// upload's record ends it.
    var fileRecorded: Bool {
        switch self {
        case .alreadyRecorded, .sent: true
        case .notPrepared, .notRecorded, .unreadable: false
        }
    }

    /// What the user is told when the file was never recorded; nil when it was.
    var refusal: String? {
        switch self {
        case .alreadyRecorded, .sent: nil
        case .notPrepared(let failure): AppCopy.fileNotSent(failure)
        case .notRecorded: AppCopy.fileNotRecorded
        case .unreadable: RoomAdminCopy.failure(.storage)
        }
    }
}

/// What the stored state says of a Send as File's file.
nonisolated enum RecordedFileState: Sendable, Equatable {
    /// It was recorded: it is on its way, sent or refused.
    case recorded
    /// It was never recorded.
    case notRecorded
    /// The stored state cannot be read now.
    case unreadable
}

/// The event the store linked to a transaction it reconciled (`event_txn`, DC 3.3).
nonisolated private enum PlacedTransactionQuery: StoreQuery {
    /// By transaction ID.
    case byTransaction

    /// The transaction ID.
    typealias Bindings = String
    /// The event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event_txn WHERE txn_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
