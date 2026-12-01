package import FabricAPI
internal import FabricSync

/// Where a timeline reads the live byte counts of its echoes' uploads (ES 1.3.8, DESIGN 3.11.8 and 3.12.1): the
/// process's transfer board, keyed by each file's `TransferID` (`TransferID.outgoing(_:part:)`). Declared here, where it
/// is read, so FabricPresentation needs nothing of FabricNet; the app composition adapts FabricNet's
/// `TransferProgressBoard` (`BoardUploadProgress`, FabricAppRole).
///
/// The source hands the counts to the timeline's own sink rather than returning a stream it made, as the sync engine's
/// `ResponseByteSource` does (CR-W13-37), so the follower's wait for the next count is whatever wait the board's counts
/// arrive on: a tracked wait on a manual clock, none at all for a source with nothing to report.
///
/// Only the process that uploads counts bytes: while another process owns the account and sends the file, nothing
/// reports here and the echo shows the figure its row records (DC 12.3, written when each file starts and ends).
nonisolated package protocol UploadProgressSource: Sendable {
    /// Hands each published count of the bytes sent for `transfer` to `receive`, the newest only, starting with the latest
    /// one while the transfer runs, until the calling task is cancelled.
    func forwardSentBytes(of transfer: TransferID, to receive: @MainActor (Int64) -> Void) async
}

/// A source that never reports a count: the echoes show the figure their rows record. What a timeline built without
/// the process's board (a unit test's context) reads.
nonisolated package struct NoUploadProgress: UploadProgressSource {
    /// The source.
    package init() {}

    /// Returns at once: there are no counts.
    package func forwardSentBytes(of transfer: TransferID, to receive: @MainActor (Int64) -> Void) async {}
}

/// The bytes of one item's upload: how many went up of how many go up. What an `OutgoingPhase.uploading` carries, named.
nonisolated struct UploadBytes: Sendable, Hashable {
    /// Bytes up.
    let done: Int64
    /// Bytes that go up: the file and its thumbnail, unless the thumbnail was skipped.
    let total: Int64
}

/// The live counts of one uploading echo's files over the figure its row records (DC 12.3: `outgoing.progress` is written
/// when each file starts and ends, so a held upload's row says nothing between the two).
///
/// The files go up one at a time, the thumbnail first (`MediaUploads.nextStep`), so at most one is in flight and the
/// recorded figure says which: a recorded `done` of 0 counts nothing yet, so the thumbnail's count and the file's count
/// both add to it (the thumbnail's last count is its whole size once it went up, until the row records it); a recorded
/// `done` above 0 counts the thumbnail (or, at the total, every file), so only the file's count adds to it and the
/// thumbnail is never counted twice. The figure shown is never below what the row records nor above the total.
///
/// A count belongs to the attempt it was reported in. When the recorded figure goes back (the uploads restarted for the
/// other upload form, C94) or its total changes (the thumbnail was skipped, C91), the counts of the earlier attempt are
/// dropped and the next reports count again.
///
/// ```swift
/// var counts = LiveUploadCounts(recorded: UploadBytes(done: 0, total: 1_000))
/// counts.record(400, of: .original)
/// counts.shown      // UploadBytes(done: 400, total: 1_000)
/// ```
nonisolated struct LiveUploadCounts: Sendable, Hashable {
    /// The figure the item's row records.
    private(set) var recorded: UploadBytes
    /// The thumbnail's latest count of this attempt, once one was reported.
    private var thumbnail: Int64?
    /// The file's latest count of this attempt, once one was reported.
    private var original: Int64?

    /// No counts yet over `recorded`.
    init(recorded: UploadBytes) {
        self.recorded = recorded
    }

    /// Takes `sent`, the newest count of `part`.
    mutating func record(_ sent: Int64, of part: TransferPart) {
        switch part {
        case .thumbnail: thumbnail = sent
        case .original: original = sent
        }
    }

    /// Follows the row's newly recorded figure; the counts of an earlier attempt go when it went back or its total changed.
    mutating func rebase(on figure: UploadBytes) {
        if figure.total != recorded.total || figure.done < recorded.done {
            thumbnail = nil
            original = nil
        }
        recorded = figure
    }

    /// The figure the echo shows: the recorded bytes plus the counts of the files the row has not recorded yet, at most
    /// the total.
    var shown: UploadBytes {
        let live = recorded.done == 0 ? Self.sum(thumbnail ?? 0, original ?? 0) : Self.sum(recorded.done, original ?? 0)
        return UploadBytes(done: min(recorded.total, live), total: recorded.total)
    }

    /// `left + right`, held at `Int64.max` rather than trapping on sizes no file has.
    private static func sum(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : value
    }
}

nonisolated extension OutgoingEchoItem {
    /// The same echo uploading with `figure`: what its row shows while the board counts its files' bytes.
    func showing(_ figure: UploadBytes) -> OutgoingEchoItem {
        OutgoingEchoItem(
            transaction: transaction, kind: kind, body: body, phase: .uploading(done: figure.done, total: figure.total), queue: queue, document: document, stamp: stamp, heldBy: heldBy,
            heldPeople: heldPeople, pendingLook: pendingLook, media: media, placement: placement, style: style)
    }
}
