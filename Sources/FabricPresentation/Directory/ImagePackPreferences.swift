package import FabricAPI
internal import FabricCore
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// The account's choice of which image packs it uses in every room (`image_packs.md`: "To make a room's image pack
/// available globally across all rooms, a user adds a reference to the pack in their `m.image_pack.rooms` account data
/// event"), for the pack lists of the composer's pickers and of Room Settings (W14.7, W14.10).
///
/// `useEverywhere` and `stopUsingEverywhere` each record one shared-document edit of `m.image_pack.rooms` (DC 13.3: read
/// the latest copy, add or remove `rooms[room][stateKey]`, `PUT`, read back) through the account's command submitter,
/// the route the recent-emoji and notification-setting edits take, so a reference another device added in between, the
/// reserved bottom-level objects and unknown keys all survive. The reads are the store's only: `references()` lists every
/// reference, a reference to a room the user left or a pack that was deleted included, so the user can always remove
/// one (the specification asks for that when a pack carries abusive content), and `isUsedEverywhere` answers for one
/// pack. Both follow sync's echo, so a caller reads again on the account feed's `accountData` scope.
///
/// Image packs are a v1.19 module, so `availability()` offers the two writes only on a server that advertises v1.19
/// (owner decision 15); received packs are shown whatever the server advertises.
///
/// ```swift
/// guard await surface.imagePacks.availability() == .offered else { return }
/// _ = await surface.imagePacks.useEverywhere(pack.id)
/// ```
nonisolated package struct ImagePackPreferences: Sendable {
    /// The first version whose servers carry the image-pack module.
    package static let firstVersion = MatrixVersion(major: 1, minor: 19)

    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's command submitter.
    private let commands: any CommandSubmitter
    /// The versions the account's server last advertised.
    private let versions: any SupportedVersionsReading

    /// The preferences of the account whose store `readers` read, recording through `commands`, gated on `versions`.
    package init(readers: ReaderPool, commands: any CommandSubmitter, versions: any SupportedVersionsReading) {
        self.readers = readers
        self.commands = commands
        self.versions = versions
    }

    /// Whether the writes are offered: only when the server is known to advertise v1.19 or later.
    package func availability() async -> ImagePackFeatureAvailability {
        await Self.availability(of: versions)
    }

    /// Whether image-pack writes are offered on the server whose versions `versions` reads (the preferences here, the
    /// pack editor in the app role).
    package static func availability(of versions: any SupportedVersionsReading) async -> ImagePackFeatureAvailability {
        guard case .known(let supported) = await versions.supportedVersions() else {
            return .serverVersionUnknown
        }
        return supported.advertises(atLeast: firstVersion) ? .offered : .notSupportedByServer
    }

    /// Records that the account uses `pack` in every room.
    package func useEverywhere(_ pack: ImagePackID) async -> ImagePackPreferenceOutcome {
        await record(.enable(pack.room, StateKey(pack.stateKey)))
    }

    /// Records that the account no longer uses `pack` outside its own room; the reference goes whether or not the store
    /// still holds the pack or its room.
    package func stopUsingEverywhere(_ pack: ImagePackID) async -> ImagePackPreferenceOutcome {
        await record(.disable(pack.room, StateKey(pack.stateKey)))
    }

    /// Whether the account's synced `m.image_pack.rooms` references `pack`.
    package func isUsedEverywhere(_ pack: ImagePackID) async throws(StoreFailure) -> Bool {
        try await readers.read { snapshot throws(StoreFailure) in try ImagePackReferences.contains(pack, in: snapshot) }.value
    }

    /// Every reference of the account's synced `m.image_pack.rooms`, in document order, resolved or with the reason it
    /// is not (`ImagePackReferences`).
    package func references() async throws(StoreFailure) -> [ImagePackReference] {
        try await readers.read { snapshot throws(StoreFailure) in try ImagePackReferences.list(in: snapshot) }.value
    }

    /// Records one edit of `m.image_pack.rooms`.
    private func record(_ patch: ImagePackRoomsPatch) async -> ImagePackPreferenceOutcome {
        do {
            let keyed = try KeyedDocumentEdit(.imagePackRooms(patch))
            _ = try await commands.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
            return .recorded
        } catch {
            Log.ui.error("an image pack preference could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }
}

/// Whether the account's server carries image packs, so their writes are offered (owner decision 15).
nonisolated package enum ImagePackFeatureAvailability: Sendable, Equatable {
    /// The server advertises v1.19 or later.
    case offered
    /// The server's advertised versions are all older than v1.19: the controls are not shown.
    case notSupportedByServer
    /// The server's versions are not known yet: the controls wait for them.
    case serverVersionUnknown
}

/// What recording a pack preference did.
nonisolated package enum ImagePackPreferenceOutcome: Sendable, Equatable {
    /// The edit was recorded; the owner sends it, and the store shows it once sync echoes the document.
    case recorded
    /// The edit could not be recorded (the inbox could not be written); nothing was sent.
    case failed
}
