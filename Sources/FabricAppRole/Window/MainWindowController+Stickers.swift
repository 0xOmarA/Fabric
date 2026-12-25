package import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
package import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI
internal import os

/// The composer's Stickers (DESIGN.md C57): the packs this conversation offers (those used in all conversations, the
/// conversation's own, its spaces') are read, the sticker picker opens from the + circle, and a sticker chosen there is
/// sent at once as `m.sticker` through the account's send path, placed as the box's text would be (its thread, or the
/// message it answers). Its row shows at once, marked until the server has it, as every message sent from the box; a
/// sticker that could not be recorded is said. Nothing is sent by opening, hovering, searching or selecting.
extension MainWindowController {
    /// Reads the packs of `composer`'s conversation and opens the sticker picker from `anchor`.
    package func chooseSticker(for composer: ComposerController, from anchor: NSView) {
        // New Message's composer before its conversation exists has nowhere to send a sticker.
        guard let session, let room = composer.model.room else {
            return
        }
        let navigation = navigationTicket
        stickerPicker?.close()
        let packs = session.surface.imagePacks
        let recents = parts.recentStickers
        let encrypted = composer.conversationEncrypted
        let feed = session.surface.feed
        let locale = parts.locale
        // Both tab menu items write account data, which a guest cannot (`guest_access.md`).
        let tabMenus = composer.model.capabilities.current.tokenAccess == .member
        let content = { (set: ImagePackSet?) in
            let shelf = StickerShelf(available: set?.packs ?? [])
            return StickerPickerContent(
                shelf: shelf, recents: recents.shown(on: shelf), encrypted: encrypted, locale: locale, loading: set?.incompleteRooms.isEmpty == false,
                unavailable: set == nil, tabMenus: tabMenus)
        }
        session.ui.spawn { [weak self, weak composer, weak anchor] ui in
            // Subscribed before the first read, so packs that land in between wake the picker.
            let commits = feed.subscribeToEveryCommit()
            let set = await Self.packs(in: room, from: packs)
            guard let self, let composer, let anchor, composer.model.room == room, self.session?.ui === ui,
                  self.isCurrentNavigation(navigation) else {
                return
            }
            let picker = StickerPickerController(content: content(set), images: self.inlineImages, presentation: self.parts.presentation)
            picker.onChoose = { [weak self, weak composer] sticker, preview in
                guard let composer, self?.session?.ui === ui else {
                    return
                }
                self?.send(sticker, preview: preview, in: room, placement: composer.model.placement, ui: ui)
                composer.window?.makeFirstResponder(composer.textView)
            }
            picker.onUseEverywhere = { pack, used in
                ui.spawn { _ in
                    let outcome = used ? await packs.useEverywhere(pack) : await packs.stopUsingEverywhere(pack)
                    if outcome == .failed {
                        Log.ui.error("a pack's use in all conversations could not be recorded")
                    }
                }
            }
            picker.onManagePacks = { [weak self, weak composer] in
                self?.manageImagePacks(returningTo: composer)
            }
            picker.pickerView.onRetryCatalogue = { [weak picker] in
                guard let picker, picker.isShown, picker.pickerView.content.unavailable else { return }
                picker.update(content(ImagePackSet(packs: [], incompleteRooms: [room])))
                ui.spawn { [weak picker] _ in
                    let updates = feed.subscribeToEveryCommit()
                    let refreshed = await Self.packs(in: room, from: packs)
                    guard let picker, picker.isShown else { return }
                    picker.update(content(refreshed))
                    if let missing = refreshed?.incompleteRooms, !missing.isEmpty {
                        await packs.requestFullState(of: missing)
                        await StickerPickerRefresh.follow(updates, in: picker, read: { await Self.packs(in: room, from: packs) }, content: content)
                    }
                }
            }
            // The account's departure closes the picker, which names its rooms and packs.
            guard let entry = ui.own(.composerSuggestions, close: { [weak picker] in picker?.close() }) else {
                return
            }
            picker.onClose = { [weak self, weak picker] in
                entry.end()
                if let self, self.stickerPicker === picker {
                    self.stickerPicker = nil
                }
            }
            self.stickerPicker = picker
            let host = composer === self.threadCard.composer ? self.threadCard.view : self.pane.view
            picker.show(from: anchor, within: host)
            guard let missing = set?.incompleteRooms, !missing.isEmpty else { return }
            // A room loaded with only part of its state: ask for the rest, and show the packs as they land.
            await packs.requestFullState(of: missing)
            await StickerPickerRefresh.follow(commits, in: picker, read: { await Self.packs(in: room, from: packs) }, content: content)
        }
    }

    /// The packs `room` offers, or a failed read of the local catalogue.
    private static func packs(in room: RoomId, from packs: ImagePackPreferences) async -> ImagePackSet? {
        do throws(StoreFailure) {
            return try await packs.available(in: room)
        } catch {
            Log.ui.error("the sticker packs could not be read: \(cases: error)")
            return nil
        }
    }

    /// Sends `sticker` into `room` placed as `placement` says, and remembers it in Recents once recorded.
    private func send(_ sticker: StickerChoice, preview: CGImage?, in room: RoomId, placement: MessagePlacement, ui: AccountUIScope) {
        guard let session else {
            return
        }
        let sends = session.stickerSends
        let recents = parts.recentStickers
        let pictures = session.mediaInterest.kept
        ui.spawn { [weak self] ui in
            let transaction = TransactionId.generate()
            if let preview { pictures.keepUpload(preview, for: transaction) }
            let outcome = await sends.send(sticker.image, in: room, placement: placement, transaction: transaction)
            if outcome == .sent {
                recents.record(sticker.key)
            } else {
                pictures.dropUpload(for: transaction)
            }
            self?.stickerSent(outcome, ui: ui)
        }
    }

    /// The send of a chosen sticker ended with `outcome`: counted when recorded, said when not.
    private func stickerSent(_ outcome: PlacedSendOutcome, ui: AccountUIScope) {
        switch outcome {
        case .sent:
            statistics.stickersSent += 1
        case .needsFullAccount(let action):
            explainNeedsFullAccount(action)
        case .notRecorded, .locationRefused, .locationFailed:
            Log.ui.error("a sticker's message could not be recorded")
            ui.inform(L10n.stickerNotRecorded(), on: window)
        }
    }

    /// Manage Packs… (DESIGN.md C57): the sheet of every pack the account uses in all conversations, a reference to a
    /// pack Fabric cannot read included, so a pack whose room was left, or that turned abusive, can always be dropped.
    /// Remove drops the reference at once and asks nothing; Done or Escape closes the sheet and returns focus to
    /// `composer`'s field.
    package func manageImagePacks(returningTo composer: ComposerController?) {
        guard let session else {
            return
        }
        let packs = session.surface.imagePacks
        let locale = parts.locale
        session.ui.spawn { [weak self, weak composer] ui in
            let read = await Self.readManagedPacks(from: packs, locale: locale)
            guard let self else { return }
            let rows: [ManagedPack]
            let unavailable: Bool
            switch read {
            case .ready(let saved):
                rows = saved
                unavailable = false
            case .unavailable:
                rows = []
                unavailable = true
            }
            let height = self.window?.contentLayoutRect.height ?? 480
            let sheet = ManagePacksViewController(packs: rows, images: self.inlineImages, availableHeight: height, readUnavailable: unavailable)
            sheet.onRemove = { id, finished in
                ui.spawn { _ in
                    let outcome = await packs.stopUsingEverywhere(id)
                    finished(outcome == .recorded)
                }
            }
            sheet.onRead = { finished in
                ui.spawn { _ in finished(await Self.readManagedPacks(from: packs, locale: locale)) }
            }
            sheet.onDone = { [weak self, weak composer] in
                self?.closeForm()
                if let composer {
                    composer.window?.makeFirstResponder(composer.textView)
                }
            }
            self.present(.managePacks, in: ui, controller: sheet)
        }
    }

    /// Resolves a saved pack list without treating a failed read as an empty list.
    private static func readManagedPacks(from packs: ImagePackPreferences, locale: Locale) async -> ManagedPackRead {
        do throws(StoreFailure) {
            let references = try await packs.references()
            return .ready(references.map { reference in
                switch reference.resolution {
                case .resolved(let pack):
                    ManagedPack(
                        id: reference.id, state: .available(
                            name: StickerPickerContent.name(of: pack, locale: locale),
                            room: RoomListText.title(RoomTitle(pack.roomName, locale: locale), locale: locale), avatar: pack.avatar))
                case .unresolved:
                    ManagedPack(id: reference.id, state: .unavailable)
                }
            })
        } catch {
            Log.ui.error("the packs used in all conversations could not be read: \(cases: error)")
            return .unavailable
        }
    }
}


/// The sticker picker's packs of rooms whose state was not loaded whole, shown as they land (`ImagePackSet.incompleteRooms`):
/// each commit reads the packs again, until none is missing or the picker closes. Closing the picker cancels the commit
/// subscription, so the wait ends at once and nothing holds the picker, or the window that opened it, after it closed,
/// even when no commit comes after the close.
///
/// ```swift
/// await StickerPickerRefresh.follow(commits, in: picker, read: { await packs(in: room) }, content: content)
/// ```
@MainActor
package enum StickerPickerRefresh {
    /// Follows `commits` while `picker` shows, reading the packs with `read` and showing them as `content` makes them; ends
    /// when the packs are complete, the picker closed, or `commits` ended. The picker's close, after its own work, cancels
    /// `commits`.
    package static func follow(
        _ commits: ChangeSubscription, in picker: StickerPickerController, read: () async -> ImagePackSet?,
        content: (ImagePackSet?) -> StickerPickerContent
    ) async {
        let closed = picker.onClose
        picker.onClose = {
            closed()
            commits.cancel()
        }
        var wakeups = commits.wakeups.makeAsyncIterator()
        while picker.isShown, await wakeups.next() != nil {
            _ = commits.drain()
            guard picker.isShown else {
                return
            }
            let now = await read()
            picker.update(content(now))
            if now?.incompleteRooms.isEmpty != false {
                return
            }
        }
    }
}
