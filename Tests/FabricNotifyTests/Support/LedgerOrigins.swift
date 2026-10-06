import CryptoKit
import FabricCore
import FabricStore
import Foundation

/// The commit origins tests apply placements with.
enum LedgerOrigins {
    /// A segment of an incremental response from `since` with `window`.
    static func stream(_ window: ObservationWindow, _ segment: BatchSegment = .final(index: 0), since: String = "s1") -> CommitOrigin {
        .syncBatch(.random(), .incremental(window), segment, position: digest(since))
    }

    /// A live segment: a continuous window of 10 s.
    static func live(since: String = "s1") -> CommitOrigin {
        stream(.continuous(span: .seconds(10)), since: since)
    }

    /// A catch-up segment: an unobserved window.
    static func catchUp(_ segment: BatchSegment = .final(index: 0), since: String = "s1") -> CommitOrigin {
        stream(.unobserved, segment, since: since)
    }

    /// A segment of the skeleton of a new store.
    static func initialSkeleton(_ segment: BatchSegment = .final(index: 0)) -> CommitOrigin {
        .syncBatch(.random(), .skeleton(.initialLogin), segment, position: skeletonDigest(epoch: 1))
    }

    /// A segment of a skeleton after a continuity loss that starts `epoch`.
    static func continuitySkeleton(epoch: Int64, _ segment: BatchSegment = .final(index: 0)) -> CommitOrigin {
        .syncBatch(.random(), .skeleton(.afterContinuityLoss), segment, position: skeletonDigest(epoch: epoch))
    }

    /// A notification gap-fill page.
    static var gapFill: CommitOrigin {
        .pagination(.random(), .notificationGapFill)
    }

    /// A page the user paginated into a visible gap of `room`.
    static func visibleGap(_ room: RoomId) -> CommitOrigin {
        .pagination(.random(), .visibleGap(room))
    }

    /// The position digest of a request from `since`.
    static func digest(_ since: String) -> SyncPositionDigest {
        try! SyncPositionDigest(bytes: Array(SHA256Bytes.of(Array(since.utf8))))
    }

    /// The position digest of a skeleton starting `epoch`.
    static func skeletonDigest(epoch: Int64) -> SyncPositionDigest {
        try! SyncPositionDigest(bytes: SHA256Bytes.of(SyncPositionDigest.skeletonPreimage(continuityEpoch: epoch)))
    }
}

/// SHA-256 for test digests.
enum SHA256Bytes {
    /// The digest of `bytes`.
    static func of(_ bytes: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: bytes))
    }
}
