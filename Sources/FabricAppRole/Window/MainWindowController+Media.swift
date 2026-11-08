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
/// a local file only, C92); in-process tests keep windows off screen, so there the original is fetched and closed
/// without a viewer, which still proves the fetch.
extension MainWindowController {
    /// Opens `item` of `timeline`'s account in its viewer; a failure tells the user why nothing opened.
    func openMedia(_ item: MediaItem, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let entry = GalleryEntry(item)
        statistics.mediaOpens += 1
        switch parts.presentation {
        case .onScreen:
            let viewing = session.viewing
            tasks.spawn { [weak self] in
                if case .failure(let failure) = await viewing.open(entry) {
                    self?.mediaOpenFailed(failure)
                }
            }
        case .offscreen:
            let opener = session.mediaOpener
            tasks.spawn { [weak self] in
                do throws(MediaOpenFailure) {
                    let file = try await opener.open(entry)
                    file.close()
                    self?.statistics.mediaFilesOpened += 1
                } catch {
                    self?.mediaOpenFailed(error)
                }
            }
        }
    }

    /// The gallery of the shown room in its window (Room Info's Media and Files).
    func showGallery(of room: RoomId) {
        guard let session else {
            return
        }
        if let open = session.galleries[room] {
            if case .onScreen = parts.presentation {
                open.showWindow(nil)
            }
            return
        }
        let surface = session.surface
        let context = GalleryContext(
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), reader: surface.readers, feed: surface.feed, scheduler: scheduler, pagination: surface.pagination,
            eviction: surface.media.repository, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale))
        let gallery = GalleryViewController(
            model: GalleryModel(context: context, room: room), files: surface.media.repository, viewing: session.viewing, limit: downloadLimit,
            onOpenFailure: { [weak self] failure in self?.mediaOpenFailed(failure) })
        let controller = GalleryWindowController(room: room, galleryViewController: gallery) { [weak session] room in
            session?.galleries[room] = nil
        }
        session.galleries[room] = controller
        statistics.galleriesShown += 1
        switch parts.presentation {
        case .onScreen: controller.showWindow(nil)
        case .offscreen: _ = gallery.view
        }
    }

    /// Sends `files` to the shown room (the composer's attachment chips, or pasted text sent as a file), one media
    /// message each, in order, placed as the composer's `placement` says (its thread, or the reply being written); a
    /// file that could not be sent tells the user why.
    func sendFiles(_ files: [FileToSend], placement: MessagePlacement) {
        guard let session, let room = session.shownRoom else {
            return
        }
        let sends = session.mediaSends
        tasks.spawn { [weak self] in
            for file in files {
                let outcome = await sends.send(file, in: room, placement: placement, caption: .none)
                self?.statistics.filesSent += outcome == .sent ? 1 : 0
                switch outcome {
                case .sent: break
                case .notPrepared(let failure): self?.parts.prompts.inform(AppCopy.fileNotSent(failure), on: self?.window)
                case .notRecorded: self?.parts.prompts.inform(AppCopy.fileNotRecorded, on: self?.window)
                }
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
    func sendAsFile(_ file: FileToSend, placement: MessagePlacement, replacing transaction: TransactionId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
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
        tasks.spawn { [weak self, weak session] in
            defer { self?.sendingAsFile.remove(transaction) }
            switch await recorded.state(of: fileTransaction, in: timeline.room) {
            case .recorded:
                self?.statistics.repeatedSendsAsFile += 1
            case .notRecorded:
                switch await sends.send(file, in: timeline.room, placement: placement, caption: .none, transaction: fileTransaction) {
                case .sent:
                    self?.statistics.filesSent += 1
                case .notPrepared(let failure):
                    self?.parts.prompts.inform(AppCopy.fileNotSent(failure), on: self?.window)
                    return
                case .notRecorded:
                    self?.parts.prompts.inform(AppCopy.fileNotRecorded, on: self?.window)
                    return
                }
            case .unreadable:
                self?.parts.prompts.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                return
            }
            guard let session else {
                return
            }
            do {
                try await drop(session, transaction, timeline.room)
            } catch {
                Log.ui.error("a message sent as a file could not be dropped: \(String(describing: error), privacy: .public)")
                self?.parts.prompts.inform(AppCopy.replacedMessageNotDropped, on: self?.window)
            }
        }
    }

    /// The transaction ID of the file Send as File sends for the unsent message `transaction`: the message's own with
    /// "-file" after it, longer than any ID Fabric generates, so it never names another send and is the same in every
    /// run.
    nonisolated package static func fileTransaction(replacing transaction: TransactionId) -> TransactionId {
        (try? TransactionId(transaction.rawValue + "-file")) ?? .generate()
    }

    /// Tells the user why a file did not open.
    private func mediaOpenFailed(_ failure: MediaOpenFailure) {
        statistics.mediaOpenFailures += 1
        Log.media.notice("a file did not open: \(String(describing: failure), privacy: .public)")
        parts.prompts.inform(failure.explanation, on: window)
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
            Log.ui.error("whether a file was sent for a message could not be read: \(String(describing: error), privacy: .public)")
            return .unreadable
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
