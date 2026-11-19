package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// The headless editor of a room's image packs (`image_packs.md`; W14.10's pack editor draws it): every change is
/// checked against the store and then expressed as one shared-document edit of the pack's `m.room.image_pack` event
/// (`ImagePackPatch`), which the owner merges onto the server's latest copy, so another admin's images and every key
/// Fabric does not know survive.
///
/// The checks, each a typed refusal before anything is recorded:
/// - a new or renamed shortcode follows the grammar, at most 100 bytes (`ImagePackShortcode`; "Clients SHOULD enforce
///   this grammar when creating or editing image packs");
/// - a shortcode is unique within its pack (the merge refuses one another editor took meanwhile);
/// - the account may send `m.room.image_pack` under the pack's state key in the room (`RoomCapabilities.sendState`): a
///   denial refuses, an unknown power level lets the server decide, as every surface does (DC 9.7);
/// - the pack exists for every change but creation.
///
/// It warns, without refusing, about an emoticon smaller than 128 by 128 pixels ("emoticons SHOULD be at least 128x128
/// pixels"), and about one whose size is not stated.
///
/// A new pack's state key is the slug of its name (lower-case letters, digits and `_`), `pack` without a usable name,
/// with `_2`, `_3`, ... added until no state key of the room's image packs has it, so creating never touches an
/// existing pack (a deleted pack's key counts as taken, so its history stays its own).
///
/// ```swift
/// let edit = try ImagePackEditor(user: me).addImage(image, to: pack, in: snapshot)
/// _ = try await commands.submit(try Command(EditSharedDocumentCommand(edit.edit), lane: edit.edit.lane, origin: .ui))
/// ```
package struct ImagePackEditor: Sendable {
    /// The smallest edge the specification recommends for an emoticon, in pixels.
    package static let recommendedEmoticonEdge = 128

    /// The account's user, whose power decides.
    private let user: UserId

    /// An editor for `user`'s account.
    package init(user: UserId) {
        self.user = user
    }

    /// A new, empty pack in `room` named `displayName` (absent: the room's name), with `avatar` and `usage`.
    package func create<Store: RoomStateQuerying & ~Copyable>(
        in room: RoomId, displayName: String?, avatar: MxcUri?, usage: [ImagePackUsage]?, in store: borrowing Store
    ) throws(ImagePackEditRefusal) -> ImagePackEdit {
        let key = try Self.newStateKey(for: displayName, in: room, in: store)
        let pack = ImagePackID(room: room, stateKey: key)
        try permit(pack, in: store)
        return try edit(pack, .create(ImagePackDescription(displayName: displayName, avatar: avatar, usage: usage)), warnings: [])
    }

    /// Sets or clears one member of `pack`'s description.
    package func describe<Store: RoomStateQuerying & ~Copyable>(_ pack: ImagePackID, _ field: ImagePackField, in store: borrowing Store)
        throws(ImagePackEditRefusal) -> ImagePackEdit
    {
        _ = try existing(pack, in: store)
        try permit(pack, in: store)
        return try edit(pack, .describe(field), warnings: [])
    }

    /// Adds the image at `url` to `pack` under `shortcode`, described by `body` and `info`; warns when an emoticon is
    /// smaller than the recommended 128 by 128 pixels or states no size.
    package func addImage<Store: RoomStateQuerying & ~Copyable>(
        _ shortcode: String, url: MxcUri, body: String?, info: MediaInfo?, to pack: ImagePackID, in store: borrowing Store
    ) throws(ImagePackEditRefusal) -> ImagePackEdit {
        let content = try existing(pack, in: store)
        let valid = try Self.shortcode(shortcode, free: content)
        try permit(pack, in: store)
        let usages = content.pack?.usage ?? []
        let emoticon = usages.isEmpty || usages.contains(.emoticon)
        return try edit(pack, .addImage(NewPackImage(shortcode: valid, url: url, body: body, info: info)), warnings: emoticon ? Self.sizeWarnings(valid, info) : [])
    }

    /// Checks that `shortcode` could be added to `pack` now, before its image is uploaded: the grammar, uniqueness,
    /// the pack's existence and the account's power, with the same refusals `addImage` gives.
    package func checkNewImage<Store: RoomStateQuerying & ~Copyable>(_ shortcode: String, for pack: ImagePackID, in store: borrowing Store)
        throws(ImagePackEditRefusal)
    {
        let content = try existing(pack, in: store)
        _ = try Self.shortcode(shortcode, free: content)
        try permit(pack, in: store)
    }

    /// Renames the image under `shortcode` (any shortcode, a malformed one included) to `newShortcode`.
    package func rename<Store: RoomStateQuerying & ~Copyable>(
        _ shortcode: String, to newShortcode: String, in pack: ImagePackID, in store: borrowing Store
    ) throws(ImagePackEditRefusal) -> ImagePackEdit {
        let content = try existing(pack, in: store)
        guard content.images.contains(where: { $0.shortcode == shortcode }) else {
            throw .imageNotFound(shortcode)
        }
        let valid = try Self.shortcode(newShortcode, free: content)
        try permit(pack, in: store)
        return try edit(pack, .renameImage(from: shortcode, to: valid), warnings: [])
    }

    /// Sets the description (`body`) of the image under `shortcode`, or clears it for nil or blank text; the image keeps
    /// its place in the pack.
    package func describeImage<Store: RoomStateQuerying & ~Copyable>(
        _ shortcode: String, body: String?, in pack: ImagePackID, in store: borrowing Store
    ) throws(ImagePackEditRefusal) -> ImagePackEdit {
        let content = try existing(pack, in: store)
        guard content.images.contains(where: { $0.shortcode == shortcode }) else {
            throw .imageNotFound(shortcode)
        }
        try permit(pack, in: store)
        let written = body.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        return try edit(pack, .describeImage(shortcode, body: written), warnings: [])
    }

    /// Removes the image under `shortcode`.
    package func remove<Store: RoomStateQuerying & ~Copyable>(_ shortcode: String, from pack: ImagePackID, in store: borrowing Store)
        throws(ImagePackEditRefusal) -> ImagePackEdit
    {
        let content = try existing(pack, in: store)
        guard content.images.contains(where: { $0.shortcode == shortcode }) else {
            throw .imageNotFound(shortcode)
        }
        try permit(pack, in: store)
        return try edit(pack, .removeImage(shortcode), warnings: [])
    }

    /// Deletes `pack`: its event's content becomes `{}`.
    package func delete<Store: RoomStateQuerying & ~Copyable>(_ pack: ImagePackID, in store: borrowing Store) throws(ImagePackEditRefusal)
        -> ImagePackEdit
    {
        _ = try existing(pack, in: store)
        try permit(pack, in: store)
        return try edit(pack, .delete, warnings: [])
    }

    /// The keyed edit of `patch` on `pack`.
    private func edit(_ pack: ImagePackID, _ patch: ImagePackPatch, warnings: [ImagePackWarning]) throws(ImagePackEditRefusal) -> ImagePackEdit {
        do {
            return ImagePackEdit(pack: pack, edit: try KeyedDocumentEdit(.imagePack(pack.room, StateKey(pack.stateKey), patch)), warnings: warnings)
        } catch {
            throw .invalidRoomState(pack.room)
        }
    }

    /// Refuses when the room's rules deny the account the pack's state event.
    private func permit<Store: RoomStateQuerying & ~Copyable>(_ pack: ImagePackID, in store: borrowing Store) throws(ImagePackEditRefusal) {
        let verdict: CapabilityVerdict
        do {
            let type = try EventType("m.room.image_pack")
            verdict = try RoomFacts(account: user).capabilities(of: pack.room, in: store).sendState(type, stateKey: pack.stateKey)
        } catch let failure as StoreFailure {
            throw .store(failure)
        } catch {
            throw .invalidRoomState(pack.room)
        }
        if case .denied(let denial) = verdict {
            throw .notPermitted(denial)
        }
    }

    /// The pack's current content, which must exist in a room the account is joined to.
    private func existing<Store: RoomStateQuerying & ~Copyable>(_ pack: ImagePackID, in store: borrowing Store) throws(ImagePackEditRefusal)
        -> ImagePackContent
    {
        do {
            guard case .interned(let nid) = try store.lookup(pack.room), try ImagePacks.isJoined(pack.room, in: store),
                let view = try RoomSettingsReading.stateContent(room: nid, type: "m.room.image_pack", stateKey: pack.stateKey, in: store),
                let content = try? ImagePackContent(json: view)
            else {
                throw ImagePackEditRefusal.packNotFound(pack)
            }
            return content
        } catch let refusal as ImagePackEditRefusal {
            throw refusal
        } catch let failure as StoreFailure {
            throw .store(failure)
        } catch {
            throw .packNotFound(pack)
        }
    }

    /// `text` as a shortcode the grammar allows and `content` does not hold.
    private static func shortcode(_ text: String, free content: ImagePackContent) throws(ImagePackEditRefusal) -> ImagePackShortcode {
        let valid: ImagePackShortcode
        do throws(ShortcodeViolation) {
            valid = try ImagePackShortcode(text)
        } catch {
            throw .invalidShortcode(error)
        }
        guard !content.images.contains(where: { $0.shortcode == valid.rawValue }) else {
            throw .duplicateShortcode(valid.rawValue)
        }
        return valid
    }

    /// The warnings about an emoticon's size.
    private static func sizeWarnings(_ shortcode: ImagePackShortcode, _ info: MediaInfo?) -> [ImagePackWarning] {
        guard case .valid(let size) = info?.size else {
            return [.emoticonSizeUnknown(shortcode.rawValue)]
        }
        guard size.width < recommendedEmoticonEdge || size.height < recommendedEmoticonEdge else {
            return []
        }
        return [.smallEmoticon(shortcode.rawValue, size)]
    }

    /// A state key for a new pack named `name` that no image pack of `room` uses.
    private static func newStateKey<Store: RoomStateQuerying & ~Copyable>(for name: String?, in room: RoomId, in store: borrowing Store)
        throws(ImagePackEditRefusal) -> String
    {
        let taken: Set<String>
        do {
            guard case .interned(let nid) = try store.lookup(room), try ImagePacks.isJoined(room, in: store) else {
                throw ImagePackEditRefusal.roomNotJoined(room)
            }
            taken = Set(try RoomSettingsReading.stateKeys(room: nid, type: "m.room.image_pack", in: store))
        } catch let refusal as ImagePackEditRefusal {
            throw refusal
        } catch let failure as StoreFailure {
            throw .store(failure)
        } catch {
            throw .roomNotJoined(room)
        }
        let base = slug(of: name ?? "") ?? "pack"
        var candidate = base
        var suffix = 2
        while taken.contains(candidate) {
            candidate = "\(base)_\(suffix)"
            suffix += 1
        }
        return candidate
    }

    /// `name` lower-cased with its ASCII letters and digits kept and every other run of characters made one `_`;
    /// `nil` when nothing is left.
    private static func slug(of name: String) -> String? {
        var slug = ""
        var pendingSeparator = false
        for character in name.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                if pendingSeparator, !slug.isEmpty {
                    slug.append("_")
                }
                pendingSeparator = false
                slug.append(character)
            } else {
                pendingSeparator = true
            }
        }
        return slug.isEmpty ? nil : String(slug.prefix(64))
    }
}

/// One checked change of one pack, ready to record.
package struct ImagePackEdit: Sendable, Equatable {
    /// The pack it changes (for a creation, the new pack's key).
    package let pack: ImagePackID
    /// The shared-document edit that records it.
    package let edit: KeyedDocumentEdit
    /// What the user should know but does not stop the change.
    package let warnings: [ImagePackWarning]
}

/// What the editor tells the user without refusing.
package enum ImagePackWarning: Sendable, Equatable {
    /// An emoticon under the recommended 128 by 128 pixels: its shortcode and declared size.
    case smallEmoticon(String, PixelSize)
    /// An emoticon whose size the image's `info` does not state: its shortcode.
    case emoticonSizeUnknown(String)
}

/// Why the editor refused a change; nothing was recorded.
package enum ImagePackEditRefusal: Error, Sendable, Equatable {
    /// The shortcode breaks the grammar.
    case invalidShortcode(ShortcodeViolation)
    /// The pack already holds the shortcode.
    case duplicateShortcode(String)
    /// The pack holds no image under the shortcode.
    case imageNotFound(String)
    /// The store holds no such pack in a room the account is joined to.
    case packNotFound(ImagePackID)
    /// The account is not joined to the room a new pack would go in.
    case roomNotJoined(RoomId)
    /// The room's power levels deny the account the pack's state event.
    case notPermitted(CapabilityDenial)
    /// The room's state could not be read as the editor needs it.
    case invalidRoomState(RoomId)
    /// The store could not be read.
    case store(StoreFailure)
}
