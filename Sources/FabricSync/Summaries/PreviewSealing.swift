internal import FabricCore
internal import FabricStore

/// The one place the summary turns a preview's user text into stored bytes and back (`room_summary
/// .preview_text`, DC 3.5, 10.3; lint L5 allowlists this file alone in FabricSync).
///
/// A preview is sealed unless the room is confirmed unencrypted (DC 2.4: message plaintext of an encrypted
/// room never rests unsealed, and a room whose encryption is not known yet may be one); in a confirmed
/// unencrypted room the column holds the UTF-8 bytes. The row key is the room's
/// integer, the row's identity for life, so a sealed preview moved to another room's row fails authentication
/// as `corruptRow`.
enum PreviewSealing {
    /// `sync.room_summary.preview_text`.
    static let column = SealedColumn(module: .sync, table: "room_summary", column: "preview_text")

    /// The row key of a room's preview: the eight big-endian bytes of its integer.
    static func rowKey(_ room: RoomNid) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: UInt64(bitPattern: room.value) >> (UInt64($0) * 8)) }
    }

    /// The UTF-8 bytes of a preview, for the audit's digest and for sealing.
    static func plaintext(_ text: UserText) -> [UInt8] {
        Array(text.revealForDisplay().utf8)
    }

    /// The column value of `preview` in `room`: sealed when `sealing` says so.
    static func stored(_ preview: SummaryPreview, room: RoomNid, sealing: PreviewProtection, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> [UInt8]?
    {
        guard case .text(let text) = preview else {
            return nil
        }
        switch sealing {
        case .sealed: return try txn.seal(plaintext(text), column: column, rowKey: rowKey(room)).bytes
        case .plain: return plaintext(text)
        }
    }

    /// The preview text stored in `bytes`.
    static func text<Store: SummaryReading & ~Copyable>(
        _ bytes: [UInt8], room: RoomNid, sealing: PreviewProtection, in store: borrowing Store
    ) throws(StoreFailure) -> UserText {
        let plaintext =
            switch sealing {
            case .sealed: try store.unseal(SealedBlob(bytes: bytes), column: column, rowKey: rowKey(room))
            case .plain: bytes
            }
        guard let text = String(validating: plaintext, as: UTF8.self) else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_summary.preview_text", defect: .outOfRange))
        }
        return UserText(text)
    }
}

/// Whether a room's preview is sealed.
enum PreviewProtection: Sendable, Equatable {
    /// Sealed: the room is encrypted, or its encryption is not known.
    case sealed
    /// Plain UTF-8: the room is confirmed unencrypted.
    case plain

    /// The protection the list's encryption display calls for.
    init(_ encryption: EncryptionDisplay) {
        switch encryption {
        case .encrypted, .encryptedDowngradeWarning, .unknown: self = .sealed
        case .unencrypted: self = .plain
        }
    }
}
