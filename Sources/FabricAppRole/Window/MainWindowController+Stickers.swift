internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// The composer's Stickers (DESIGN.md C57): the packs this conversation offers (those used in all conversations, the
/// conversation's own, its spaces') are read, the sticker picker opens from the + circle, and a sticker chosen there is
/// sent at once as `m.sticker` through the account's send path, placed as the box's text would be (its thread, or the
/// message it answers). Its row shows at once, marked until the server has it, as every message sent from the box; a
/// sticker that could not be recorded is said. Nothing is sent by opening, hovering, searching or selecting.
extension MainWindowController {
    /// Reads the packs of `composer`'s conversation and opens the sticker picker from `anchor`.
    func chooseSticker(for composer: ComposerController, from anchor: NSView) {
        // New Message's composer before its conversation exists has nowhere to send a sticker.
        guard let session, let room = composer.model.room else {
            return
        }
        stickerPicker?.close()
        let packs = session.surface.imagePacks
        let recents = parts.recentStickers
        let encrypted = composer.model.roomEncryption == .encrypted
        session.ui.spawn { [weak self, weak composer, weak anchor] ui in
            let available: [ImagePack]
            do throws(StoreFailure) {
                available = try await packs.available(in: room).packs
            } catch {
                Log.ui.error("the sticker packs could not be read: \(cases: error)")
                available = []
            }
            guard let self, let composer, let anchor, composer.model.room == room else {
                return
            }
            let shelf = StickerShelf(available: available)
            let content = StickerPickerContent(shelf: shelf, recents: recents.shown(on: shelf), encrypted: encrypted, locale: self.parts.locale)
            let picker = StickerPickerController(content: content, images: session.inlineImages, presentation: self.parts.presentation)
            picker.onChoose = { [weak self, weak composer] sticker in
                guard let composer else {
                    return
                }
                self?.send(sticker, in: room, placement: composer.model.placement, ui: ui)
                composer.window?.makeFirstResponder(composer.textView)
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
            picker.show(from: anchor)
        }
    }

    /// Sends `sticker` into `room` placed as `placement` says, and remembers it in Recents once recorded.
    private func send(_ sticker: StickerChoice, in room: RoomId, placement: MessagePlacement, ui: AccountUIScope) {
        guard let session else {
            return
        }
        let sends = session.stickerSends
        let recents = parts.recentStickers
        ui.spawn { [weak self] ui in
            let outcome = await sends.send(sticker.image, in: room, placement: placement)
            if outcome == .sent {
                recents.record(sticker.key)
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
}
