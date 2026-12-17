internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import os

/// The last check before a send's bytes leave in clear (DC 12.4, EI 1.17): every `PUT` of a room event that is not
/// `m.room.encrypted` (bar `EncryptionDecision.goesInClear`: `m.room.redaction` and a bare `m.reaction`) and every
/// upload of a file in plaintext mode passes it, in `SendRequests`, the one place `sync.sendRoomEvent` hands either to
/// the network. It refuses when the store says the room is encrypted, or expects it encrypted (`ExpectedEncryption`),
/// or cannot be read; the step then answers `clearRefused`, which sends the item back to its prerequisites to be
/// planned again, encrypted or waiting (or, when the send's decision still says clear, ends the attempt not sent as
/// `couldNotEncrypt`, `SendRecording`), never sent as it was. The decision upstream (`SendGate`, `freeze`) should never have made such bytes; this check holds
/// even when a caller is wrong, whatever planned the bytes and whenever the room's state changed after they were frozen.
///
/// ```swift
/// guard await !ClearSendGuard(readers: context.readers).refuses(payload.room) else { return .clearRefused }
/// ```
struct ClearSendGuard {
    /// Reader snapshots of the account's store.
    let readers: ReaderPool

    /// Whether bytes in clear for `room` must not leave: the room is encrypted, expected encrypted, or the store could
    /// not tell.
    func refuses(_ room: RoomId) async -> Bool {
        let verdict = try? await readers.read { snapshot throws(StoreFailure) -> Bool in try Self.storeRefuses(room, in: snapshot) }.value
        guard verdict == false else {
            Log.sync.fault("plaintext refused for a room that is or is expected encrypted; the send is planned again or, when its decision still says clear, ends not sent")
            return true
        }
        return false
    }

    /// Whether the store, as `txn` reads it, says bytes in clear for `room` must not leave: the room is encrypted or
    /// expected encrypted.
    static func storeRefuses<T: ReadableTransaction & ~Copyable>(_ room: RoomId, in txn: borrowing T) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return false
        }
        if case .encrypted = try RoomEncryptionStore.encryption(of: nid, in: txn) {
            return true
        }
        return try ExpectedEncryption.isExpected(nid, in: txn)
    }

    /// Whether an event of `wireType` with `content` goes out in clear where it must not: anything but `m.room.encrypted`,
    /// bar what may leave in clear into an encrypted room (`EncryptionDecision.goesInClear`: the redaction servers must
    /// read, and a reaction in its bare form, whose relation is clear in any case; an `m.reaction` with anything more is
    /// refused like a message).
    static func isClear(_ wireType: EventType, content: JSONObject) -> Bool {
        wireType.rawValue != "m.room.encrypted" && !EncryptionDecision.goesInClear(wireType, content: content)
    }
}
