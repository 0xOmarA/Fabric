package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricPresentation
package import FabricProtocol
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// The image-pack editor of one account (`image_packs.md`; the pack editor of Room Settings, W14.10, draws it): each
/// change is checked by FabricSync's `ImagePackEditor` against the store (the shortcode grammar, uniqueness, the pack's
/// existence and the account's power to send `m.room.image_pack`) and recorded as one shared-document edit of the pack,
/// which the owner merges onto the server's latest copy (DC 13.3).
///
/// `uploadAndAdd` uploads a picked file first and adds it under its shortcode once the server gave it a content URI.
/// The checks run before the upload, so a refused shortcode uploads nothing; the upload goes through the current lease
/// (`AccountRuntime.uploadMedia`), since an upload changes the server's state and only the owner sends such requests,
/// and while another process owns the account it answers `notOwned` without uploading.
///
/// Image packs are a v1.19 module: `availability()` offers the editor only on a server that advertises v1.19 (owner
/// decision 15), as `ImagePackPreferences` does.
///
/// ```swift
/// let outcome = await surface.packEditor.uploadAndAdd(file, as: "party_parrot", body: "Party parrot", info: info, to: pack)
/// ```
nonisolated package struct ImagePackEditorBackend: Sendable {
    /// The account and its device.
    private let device: OwnDevice
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's command submitter.
    private let commands: any CommandSubmitter
    /// The ownership coordinator, for the lease an upload goes through.
    private let coordinator: OwnershipCoordinator
    /// The versions the account's server last advertised.
    private let versions: any SupportedVersionsReading

    /// The editor of `device`'s account over its `readers` and `commands`, uploading through `coordinator`'s lease,
    /// gated on `versions`.
    package init(
        device: OwnDevice, readers: ReaderPool, commands: any CommandSubmitter, coordinator: OwnershipCoordinator, versions: any SupportedVersionsReading
    ) {
        self.device = device
        self.readers = readers
        self.commands = commands
        self.coordinator = coordinator
        self.versions = versions
    }

    /// Whether the editor is offered: only when the server is known to advertise v1.19 or later.
    package func availability() async -> ImagePackFeatureAvailability {
        await ImagePackPreferences.availability(of: versions)
    }

    /// Creates an empty pack in `room` named `displayName` (absent: the room's name), with `avatar` and `usage`.
    package func create(in room: RoomId, displayName: String?, avatar: MxcUri?, usage: [ImagePackUsage]?) async -> ImagePackEditOutcome {
        await record { editor, snapshot throws(ImagePackEditRefusal) in
            try editor.create(in: room, displayName: displayName, avatar: avatar, usage: usage, in: snapshot)
        }
    }

    /// Sets or clears one member of `pack`'s description.
    package func describe(_ pack: ImagePackID, _ field: ImagePackField) async -> ImagePackEditOutcome {
        await record { editor, snapshot throws(ImagePackEditRefusal) in try editor.describe(pack, field, in: snapshot) }
    }

    /// Adds an image already in the media repository to `pack` under `shortcode`.
    package func addImage(_ shortcode: String, url: MxcUri, body: String?, info: MediaInfo?, to pack: ImagePackID) async -> ImagePackEditOutcome {
        await record { editor, snapshot throws(ImagePackEditRefusal) in
            try editor.addImage(shortcode, url: url, body: body, info: info, to: pack, in: snapshot)
        }
    }

    /// Renames the image under `shortcode` to `newShortcode`.
    package func rename(_ shortcode: String, to newShortcode: String, in pack: ImagePackID) async -> ImagePackEditOutcome {
        await record { editor, snapshot throws(ImagePackEditRefusal) in try editor.rename(shortcode, to: newShortcode, in: pack, in: snapshot) }
    }

    /// Removes the image under `shortcode`.
    package func remove(_ shortcode: String, from pack: ImagePackID) async -> ImagePackEditOutcome {
        await record { editor, snapshot throws(ImagePackEditRefusal) in try editor.remove(shortcode, from: pack, in: snapshot) }
    }

    /// Deletes `pack`.
    package func delete(_ pack: ImagePackID) async -> ImagePackEditOutcome {
        await record { editor, snapshot throws(ImagePackEditRefusal) in try editor.delete(pack, in: snapshot) }
    }

    /// Uploads `file` and adds it to `pack` under `shortcode`, described by `body` and `info`: refused before the upload
    /// when the shortcode or the account's power does not allow it.
    package func uploadAndAdd(_ file: StagedFile, as shortcode: String, body: String?, info: MediaInfo?, to pack: ImagePackID) async
        -> ImagePackEditOutcome
    {
        let editor = ImagePackEditor(user: device.user)
        if case .failure(let refusal) = await checked({ snapshot throws(ImagePackEditRefusal) in try editor.checkNewImage(shortcode, for: pack, in: snapshot) }) {
            return .refused(refusal)
        }
        guard let runtime = await coordinator.runtime(of: device.account) else {
            return .uploadFailed(.notOwned)
        }
        let uri: MxcUri
        do {
            uri = try await runtime.uploadMedia(file, owner: "imagePack-\(pack.room.rawValue)-\(pack.stateKey)-\(shortcode)")
        } catch {
            Log.ui.error("a pack image upload failed: \(String(describing: error), privacy: .public)")
            return .uploadFailed(.refusedOrUnreachable)
        }
        return await addImage(shortcode, url: uri, body: body, info: info, to: pack)
    }

    /// Checks one change in a snapshot and records it.
    private func record(_ change: @escaping @Sendable (ImagePackEditor, borrowing ReadTransaction) throws(ImagePackEditRefusal) -> ImagePackEdit) async
        -> ImagePackEditOutcome
    {
        let editor = ImagePackEditor(user: device.user)
        let edit: ImagePackEdit
        switch await checked({ snapshot throws(ImagePackEditRefusal) in try change(editor, snapshot) }) {
        case .success(let checked): edit = checked
        case .failure(let refusal): return .refused(refusal)
        }
        do {
            _ = try await commands.submit(try Command(EditSharedDocumentCommand(edit.edit), lane: edit.edit.lane, origin: .ui))
            return .recorded(edit.pack, warnings: edit.warnings)
        } catch {
            Log.ui.error("an image pack edit could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }

    /// What `body` makes of one snapshot: its value, or the editor's refusal, a store that could not be read included.
    private func checked<Value: Sendable>(_ body: @escaping @Sendable (borrowing ReadTransaction) throws(ImagePackEditRefusal) -> Value) async
        -> Result<Value, ImagePackEditRefusal>
    {
        do throws(StoreFailure) {
            return try await readers.read { snapshot throws(StoreFailure) -> Result<Value, ImagePackEditRefusal> in
                do throws(ImagePackEditRefusal) {
                    return .success(try body(snapshot))
                } catch {
                    if case .store(let failure) = error {
                        throw failure
                    }
                    return .failure(error)
                }
            }.value
        } catch {
            return .failure(.store(error))
        }
    }
}

/// What one pack edit did.
nonisolated package enum ImagePackEditOutcome: Sendable, Equatable {
    /// The edit was recorded for `pack`; the owner sends it, and the room shows it once sync echoes the event. The
    /// warnings are for the user and stopped nothing.
    case recorded(ImagePackID, warnings: [ImagePackWarning])
    /// The editor refused it; nothing was recorded or uploaded.
    case refused(ImagePackEditRefusal)
    /// The upload did not give a content URI; nothing was recorded.
    case uploadFailed(ImagePackUploadFailure)
    /// The edit could not be recorded (the inbox could not be written); nothing was sent.
    case failed
}

/// Why a pack image's upload gave no content URI.
nonisolated package enum ImagePackUploadFailure: Sendable, Equatable {
    /// Another process owns the account, so this one sends no upload.
    case notOwned
    /// The server refused the upload or could not be reached.
    case refusedOrUnreachable
}
