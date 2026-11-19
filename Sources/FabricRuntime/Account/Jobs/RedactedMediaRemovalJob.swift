internal import FabricAPI
internal import FabricCore
package import FabricStore
internal import FabricSync
package import FabricWork
package import Foundation
internal import os

/// `media.redactedRemoval` (ES 1.5.3 "Redactions evict", `anyOwner`): removes from the account's media cache the files
/// of a deleted message's attachments, its picture, video, audio or file and their thumbnails, which the transaction
/// that applied the deletion marked (`RedactedMedia`). It runs in whichever process owns the account, the background
/// part included, so a picture someone deleted leaves this Mac when the deletion arrives, not when someone opens the
/// conversation's files; marks a process left when it ended are drained by the next owner.
///
/// Each chunk removes the files of up to `chunk` URIs (`MediaCacheFiles`, without the cache's index, which only the app
/// opens; a row left without its file is deleted at its next lookup or by the app's launch sweep) and deletes their
/// marks.
///
/// ```swift
/// try jobs.register(RedactedMediaRemovalJob(cacheFolder: context.store.paths.mediaCache))
/// ```
package struct RedactedMediaRemovalJob: DeferredJob {
    /// `media.redactedRemoval`.
    package static let name = RedactedMedia.job
    /// Either role: the background part applies deletions too.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Soon after the deletion: what someone removed for everyone should not wait behind housekeeping.
    package static let priority = JobPriority.high
    /// The most URIs one chunk removes.
    static let chunk = 100

    /// The account's media cache folder.
    private let cacheFolder: URL

    /// A job removing from `cacheFolder`.
    package init(cacheFolder: URL) {
        self.cacheFolder = cacheFolder
    }

    /// The next marks.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[JobMark]> {
        let marks = try JobMarks.next(job: Self.name, limit: Self.chunk, in: snapshot)
        return marks.isEmpty ? .drained : .chunk(marks)
    }

    /// Removes the files of the marks' URIs.
    package func compute(_ plan: [JobMark]) async throws(JobFailure) -> RemovedMedia {
        let removed = MediaCacheFiles.remove(of: plan.compactMap(RedactedMedia.uri(of:)), in: cacheFolder)
        if !removed.isEmpty {
            Log.media.info("files of deleted messages removed from the media cache: \(removed.count, privacy: .public)")
        }
        return RemovedMedia(marks: plan, files: removed.count)
    }

    /// Deletes the marks of the chunk.
    package func commit(_ output: RemovedMedia, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        for mark in output.marks {
            try JobMarks.remove(job: Self.name, item: mark.item, in: &txn)
        }
        return .progressed(processed: output.marks.count)
    }
}

/// What one chunk of `media.redactedRemoval` did.
package struct RemovedMedia: Sendable, Equatable {
    /// The marks it drained.
    package let marks: [JobMark]
    /// The files it removed.
    package let files: Int
}
