internal import FabricAPI
internal import FabricCore
internal import FabricStore
internal import FabricWork

/// What the server keeps of a send the user cancels (`QueueEditing.cancel`), read inside the cancel's import transaction
/// from the send's committed uploads and the process's running transfer.
///
/// | The cancel came | The server keeps | `left` |
/// |---|---|---|
/// | before any byte, or with part of the file's body still to go | at most an empty reserved media ID, which expires unused | `nil`: the cancel was in time |
/// | after every byte of the file was handed over, before the answer | the file, or nothing: no request tells | `possiblyFile` |
/// | after the file's upload was answered | the file | `file` |
/// | with the file stopped in time but the thumbnail up | the thumbnail | `previewOnly` |
/// | as Delete Message, after the send failed for good past its uploads | the file | `file` |
///
/// The engine closes the running request once the cancel's commit removed the intent, so a body still partly to go
/// never reaches the server whole. Its standing is read from the transfer board of this process, the one whose engine
/// runs the upload (the importer runs in the account's owner). The read and the request's close are a few milliseconds
/// apart: a body whose last bytes leave in between is reported in time although the server may store it.
struct LeftUploads {
    /// The process's uploads.
    let transfers: any TransferSender

    /// What the server keeps of the send intent `header` of `item`, or `nil` when it keeps no file of it: no send with
    /// files, or a cancel before any part was whole on the server.
    func left(by header: IntentHeader, item: TransactionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> LeftUpload? {
        guard header.kind == SendRoomEventKind.id, case .found(let payload) = try IntentRecords.payload(of: header.id, as: SendRoomEventKind.self, in: txn),
            case .files(let uploads) = payload.media
        else {
            return nil
        }
        let protection: LeftProtection
        switch uploads.mode {
        case .ciphertext: protection = .encrypted
        case .plaintext: protection = .readable
        case .undecided: return nil
        }
        let step = SendRoomEventStep(rawValue: header.step)
        if case .uploaded = uploads.file.state {
            return LeftUpload(reach: .file, protection: protection)
        }
        if step == .uploadFile, transfers.bodyStanding(of: .outgoing(item, part: .original)) == .wholeBodySent {
            return LeftUpload(reach: .possiblyFile, protection: protection)
        }
        switch uploads.thumbnail {
        case .file(let thumbnail):
            if case .uploaded = thumbnail.state {
                return LeftUpload(reach: .previewOnly, protection: protection)
            }
            if step == .uploadThumbnail, transfers.bodyStanding(of: .outgoing(item, part: .thumbnail)) == .wholeBodySent {
                return LeftUpload(reach: .previewOnly, protection: protection)
            }
            return nil
        case .none, .skipped:
            return nil
        }
    }
}
