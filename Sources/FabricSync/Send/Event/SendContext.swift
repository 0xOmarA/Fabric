package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricStore
package import Foundation

/// Everything the send kinds read and call outside their payloads (DC 12.4, 12.5): the account, the request
/// coordinator and its transfers, DC's room facts as EI reads them, EI's encryption service and verification
/// flows, the custody mirror, the store's readers and change feed (for readiness waits), the account's staging
/// folder, the root of decrypt-for-upload's temporary plaintext, the server's upload limit and advertised versions, and
/// the homeserver's clock, against which a reserved media ID's `unused_expires_at` is read.
///
/// One context serves every send kind of one owned account; the runtime builds it with the account's
/// `EncryptionService`, so the decision, the shares and the encryption of a send use one wait registry.
///
/// ```swift
/// let context = SendContext(device: own, sender: coordinator, transfers: coordinator, facts: roomFacts, encryption: service,
///                           verification: flows, custody: mirror, readers: readers, feed: feed, staging: paths.staging,
///                           temporary: .current, uploadLimit: StoredUploadLimit(), versions: StoredServerVersions(readers: readers),
///                           homeserverClock: clock, time: lease.time)
/// try SendPipeline(context: context).register(into: &kinds)
/// ```
package struct SendContext: Sendable {
    /// The device the requests are sent for.
    package let device: OwnDevice
    /// The request coordinator.
    package let sender: any RequestSender
    /// The coordinator's uploads.
    package let transfers: any TransferSender
    /// DC's room facts in EI's terms (the same functions EI uses, C35, C50).
    package let facts: any RoomFactsSource
    /// EI's encryption service.
    package let encryption: EncryptionService
    /// EI's verification flows: a sent in-room request's event ID becomes its flow's ID (EI 1.24).
    package let verification: VerificationService
    /// The custody mirror (EI 1.7).
    package let custody: any SendCustody
    /// Snapshots for readiness waits.
    package let readers: ReaderPool
    /// The in-process change feed, which readiness waits follow.
    package let feed: ChangeFeed
    /// `accounts/<key>/staging/`, where ES stages outgoing files as ciphertext.
    package let staging: URL
    /// Where decrypt-for-upload writes its temporary plaintext.
    package let temporary: TemporaryPlaintextRoot
    /// The server's `m.upload.size`.
    package let uploadLimit: any UploadLimitSource
    /// The versions the server advertised, as the store last recorded them: the parameter name a join's or knock's
    /// servers travel under (`JoinRouting`, N05).
    package let versions: any SupportedVersionsReading
    /// The homeserver's clock (EI's estimate from response `Date`s): a reserved media ID whose `unused_expires_at` it
    /// passed gets a new ID without its bytes being sent to the dead one (R181).
    package let homeserverClock: any HomeserverClock
    /// The clock of readiness bounds.
    package let time: TimeSource

    /// The account's identity session, which a room created with addresses takes its identity server credentials from.
    package let identity: IdentityReach
    /// The census of the account's composition (backbone 6.4), where decrypt-for-upload counts its open file and the
    /// chunks it holds.
    package let census: ResourceCensus
    /// The watches `prepareShares` opens for its readiness wait (`ShareWaitWatches`), shared by the copies of this
    /// context, which lives as long as the lease that built it (`OwnerAssembly.sendContext`).
    let shareWatches: ShareWaitWatches

    /// A context from its parts; a composition passes its own `census`, the default is a census nobody reads.
    package init(
        device: OwnDevice, sender: any RequestSender, transfers: any TransferSender, facts: any RoomFactsSource, encryption: EncryptionService,
        verification: VerificationService, custody: any SendCustody, readers: ReaderPool, feed: ChangeFeed, staging: URL, temporary: TemporaryPlaintextRoot,
        uploadLimit: any UploadLimitSource, versions: any SupportedVersionsReading, homeserverClock: any HomeserverClock, time: TimeSource,
        identity: IdentityReach = .notComposed, census: ResourceCensus = .standalone()
    ) {
        self.census = census
        self.device = device
        self.sender = sender
        self.transfers = transfers
        self.facts = facts
        self.encryption = encryption
        self.verification = verification
        self.custody = custody
        self.readers = readers
        self.feed = feed
        self.staging = staging
        self.temporary = temporary
        self.uploadLimit = uploadLimit
        self.versions = versions
        self.homeserverClock = homeserverClock
        self.time = time
        self.identity = identity
        shareWatches = ShareWaitWatches()
    }

    /// The account's own user.
    package var account: UserId { device.user }
}

/// The custody mirror as the send path reads it (EI 1.7, DC 12.2): the readiness waits of `OutboundCustody`
/// plus the mirror's state read without waiting, which the prerequisites check (an encrypted send waits
/// unfrozen while the keychain is locked) and the freezing step rechecks inside its transaction.
///
/// FabricRuntime implements it over FabricAccount's `CustodyMirror` (`state`, `stateChanges()`, `ensure(atLeast:)`)
/// and the identity gate, keeping the last published state in memory so `availability()` never waits; FabricSync
/// cannot import FabricAccount (backbone G2), so the contract is declared here, at the lowest consuming level.
package protocol SendCustody: OutboundCustody {
    /// The mirror's state as last published: writable, or unavailable since its last failed write.
    func availability() -> MirrorAvailability
}

/// Whether the custody mirror can be written (EI 1.7 `CustodyMirror.state`).
package enum MirrorAvailability: Sendable, Hashable {
    /// The last write succeeded, or none failed.
    case writable
    /// The last write failed (a locked keychain); nothing new is frozen until the next success.
    case unavailable
}

/// The server's upload limit as the send's `checkLimits` step reads it inside its transaction (DC 12.5, C91):
/// FabricRuntime's `StoredUploadLimit` reads the account's stored `ServerFacts.mediaConfig` from the same transaction,
/// so each account's own server decides, and a refresh `ServerFactsJob` recorded is the limit the next send sees.
package protocol UploadLimitSource: Sendable {
    /// The largest upload the server accepts, as the store holding `txn` last recorded it.
    func uploadLimit(in txn: borrowing WriteTransaction) throws(StoreFailure) -> UploadLimit
}

/// The server's `m.upload.size`.
package enum UploadLimit: Sendable, Hashable {
    /// The server states this many bytes.
    case bytes(Int64)
    /// Not known (never fetched, or the server states none): the server's 413 decides.
    case unknown
}

/// The folder whose `Fabric-<pid>/` subfolder holds decrypt-for-upload's temporary plaintext (DC 12.5): the
/// process's temporary folder in production (`TMPDIR`, the user's own `0700` folder under `/var/folders`), a scratch
/// folder in tests (lint L16).
///
/// Each plaintext lives in a `0700` folder as a `0600` file with a random name, readable only by the user's own processes
/// and the administrator, and only while its upload runs: the upload step deletes it when it returns, whether it
/// succeeded, failed or was cancelled (`MediaTransfer.upload`). The process runtime deletes its own folder when its run
/// ends (a quit) and, when a run starts, the folders of processes that no longer run (a crash or a kill), so nothing a
/// dead process decrypted outlives the next launch of the app or the agent (`ProcessRuntime.run`).
package struct TemporaryPlaintextRoot: Sendable, Hashable {
    /// The folder.
    package let url: URL

    /// A root at `url`.
    package init(url: URL) {
        self.url = url
    }

    /// The process's temporary folder.
    package static var current: TemporaryPlaintextRoot {
        TemporaryPlaintextRoot(url: FileManager.default.temporaryDirectory)
    }

    /// `Fabric-<pid>/` inside the root, which the launch sweep empties.
    var processFolder: URL {
        folder(of: ProcessInfo.processInfo.processIdentifier)
    }

    /// The folder of process `pid`.
    func folder(of pid: Int32) -> URL {
        url.appending(path: "\(Self.prefix)\(pid)", directoryHint: .isDirectory)
    }

    /// The prefix of every process's folder.
    static let prefix = "Fabric-"

    /// Deletes this process's folder and whatever plaintext is still in it: the process's run ended.
    package func removeOwn() {
        try? FileManager.default.removeItem(at: processFolder)
    }

    /// Deletes the folders of the processes `isRunning` says no longer run (a crash or a kill left them), never this
    /// process's; how many it deleted.
    @discardableResult
    package func sweepEnded(isRunning: (Int32) -> Bool = TemporaryPlaintextRoot.isRunning) -> Int {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        let ended = names.compactMap { name -> Int32? in
            guard name.hasPrefix(Self.prefix), let pid = Int32(name.dropFirst(Self.prefix.count)), pid > 0, pid != own, !isRunning(pid) else {
                return nil
            }
            return pid
        }
        ended.forEach { try? FileManager.default.removeItem(at: folder(of: $0)) }
        return ended.count
    }

    /// Whether process `pid` runs, by `kill(pid, 0)`: only `ESRCH` proves it gone, so a process of another user, or one
    /// the call may not signal, counts as running and keeps its folder.
    package static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }
}
