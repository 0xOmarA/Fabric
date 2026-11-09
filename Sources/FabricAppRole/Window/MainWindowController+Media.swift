internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricMedia
internal import FabricPresentation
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

    /// Quick Look over `items` of the shown account from the one at `index` (DESIGN.md 3.6.2, 3.6.5: the Files tab's
    /// files, Recent Photos' photos), ← and → stepping through them; each original is fetched as `openMedia` fetches
    /// one. In-process tests keep the window off screen: there the original of the file chosen is fetched and closed.
    func openQuickLook(_ items: [MediaItem], at index: Int, account: AccountKey) {
        guard let session, session.surface.key == account, let series = QuickLookSeries(entries: items.map(GalleryEntry.init), index: index) else {
            return
        }
        statistics.quickLookSeries.append(series)
        let opener = session.mediaOpener
        switch parts.presentation {
        case .onScreen:
            let controller = QuickLookSeriesWindowController(series: series) { [weak self] entry in
                do throws(MediaOpenFailure) {
                    return try await opener.open(entry)
                } catch {
                    self?.mediaOpenFailed(error)
                    return nil
                }
            } onClose: { [weak self] closed in
                self?.quickLooks.removeAll { $0 === closed }
            }
            guard let controller else {
                return
            }
            quickLooks.append(controller)
            controller.showWindow(nil)
        case .offscreen:
            tasks.spawn { [weak self] in
                do throws(MediaOpenFailure) {
                    let file = try await opener.open(series.current)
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
    /// It happens once per message: from the click until the message is gone, a second Send as File (the inline fix
    /// again, or the fix menu's item) is ignored, so the message never becomes two files. A file that was sent while its
    /// message could not be dropped says so, and the message keeps only its Delete Message working; a file that was not
    /// sent lets Send as File be tried again.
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
        tasks.spawn { [weak self, weak session] in
            let outcome = await sends.send(file, in: timeline.room, placement: placement, caption: .none)
            switch outcome {
            case .sent:
                self?.statistics.filesSent += 1
                guard let session else {
                    return
                }
                do {
                    try await drop(session, transaction, timeline.room)
                } catch {
                    Log.ui.error("a message sent as a file could not be dropped: \(String(describing: error), privacy: .public)")
                    self?.parts.prompts.inform(AppCopy.replacedMessageNotDropped, on: self?.window)
                }
            case .notPrepared(let failure):
                self?.sendingAsFile.remove(transaction)
                self?.parts.prompts.inform(AppCopy.fileNotSent(failure), on: self?.window)
            case .notRecorded:
                self?.sendingAsFile.remove(transaction)
                self?.parts.prompts.inform(AppCopy.fileNotRecorded, on: self?.window)
            }
        }
    }

    /// Tells the user why a file did not open.
    private func mediaOpenFailed(_ failure: MediaOpenFailure) {
        statistics.mediaOpenFailures += 1
        Log.media.notice("a file did not open: \(String(describing: failure), privacy: .public)")
        parts.prompts.inform(failure.explanation, on: window)
    }
}
