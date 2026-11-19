package import FabricCore
package import FabricStore
package import FabricWork
package import Foundation
internal import os

/// The cleanup pass of staged media (DC 12.5, 16): deletes the staged ciphertext that no live send, room photo or hold
/// refers to anymore, after the transactions that ended them committed (a send cancelled or dismissed, a hold whose
/// window ended), and what a crash or a kill left.
///
/// Only names the staging writer makes are judged: 32 lower-case hexadecimal digits for a finished file and
/// `.<name>.partial` for one being written. `spill/`, `profile-photo/`, the history bundles' files (each download removes its own and an earlier process's, `LocatorBundleMedia`) and anything else in
/// the folder belong to other owners and are never touched.
///
/// A file is staged before its command reaches the store (the composer's preparer and the agent's file intake run in
/// their own processes, then submit to the inbox), so a file nothing refers to may be one whose send is still on its
/// way. The pass tells the two apart with a mark on the file itself: every pass sets the modification date of each
/// file a live intent refers to to the start of 1970 (`releasedMark`). A file with the mark that no live intent
/// refers to anymore had its send end, and is deleted at once by any later pass, this process's or the next launch's.
/// A file without the mark was never seen referred to: it is deleted only once its own modification date is
/// `unclaimedAge` old, and only while the inbox holds no command (a command waiting there may name it). Its key never
/// reached the store, so it is ciphertext nothing on this Mac can read. A `.partial` file is deleted once it is
/// `unclaimedAge` old: a writer still writing it keeps its date current.
///
/// One pass runs after the lease's first import pass (what the previous process left) and after every change to the
/// outgoing work (`follow`). A file only ages between passes when nothing claimed it yet, so a timer runs only while such
/// a file (or a partial one) is younger than `unclaimedAge`, and only until the first of them is old enough: an idle
/// account whose staging folder holds nothing the sweep could later delete leaves no timer (the idle owner's sleepers,
/// backbone 3.7).
///
/// ```swift
/// let sweep = StagedMediaSweep(readers: readers, staging: paths.staging, inbox: inbox)
/// let report = try await sweep.sweep(now: Date())
/// ```
package struct StagedMediaSweep: Sendable {
    /// How old a staged file nothing ever referred to must be before it is deleted: longer than any send takes from
    /// its staging to its inbox commit (a preparation's last file and its thumbnail, an agent call's `wait_seconds` of at
    /// most 30 s per file).
    package static let unclaimedAge: Duration = .seconds(3_600)
    /// The modification date of a staged file a live intent was seen referring to.
    package static let releasedMark = Date(timeIntervalSince1970: 0)
    /// When the next pass runs after a pass that could not read the store, with no outgoing change before it.
    package static let retryAfterFailure: Duration = .seconds(3_600)

    /// Store snapshots.
    private let readers: ReaderPool
    /// `accounts/<key>/staging/`.
    private let staging: URL
    /// The account's inbox, whose commands may name files no intent refers to yet.
    private let inbox: any CommandInbox

    /// A sweep over `readers`, the account's staging folder and its inbox.
    package init(readers: ReaderPool, staging: URL, inbox: any CommandInbox) {
        self.readers = readers
        self.staging = staging
        self.inbox = inbox
    }

    /// One pass at the Mac's time `now`: marks every referenced file, deletes released ones and old unclaimed ones.
    package func sweep(now: Date) async throws(StoreFailure) -> StagedSweepReport {
        let referenced = try await readers.read { snapshot throws(StoreFailure) in try Self.referencedNames(in: snapshot) }.value
        let unclaimed = await unclaimedPolicy()
        let cutoff = now.addingTimeInterval(-Double(Self.unclaimedAge.components.seconds))
        var report = StagedSweepReport()
        let age = Double(Self.unclaimedAge.components.seconds)
        for entry in Self.entries(of: staging) {
            guard let values = try? entry.url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true,
                let modified = values.contentModificationDate
            else {
                continue
            }
            switch entry.name {
            case .staged(let name) where referenced.contains(name):
                if modified != Self.releasedMark {
                    try? FileManager.default.setAttributes([.modificationDate: Self.releasedMark], ofItemAtPath: entry.url.path(percentEncoded: false))
                }
                report.kept.append(name)
            case .staged(let name) where modified == Self.releasedMark:
                Self.remove(entry, as: name, into: &report.released)
            case .staged(let name) where unclaimed == .deleteOld && modified <= cutoff:
                Self.remove(entry, as: name, into: &report.unclaimed)
            case .partial(let name) where modified <= cutoff:
                Self.remove(entry, as: name, into: &report.unclaimed)
            case .staged(let name):
                report.waiting.append(name)
                if modified > cutoff {
                    report.ages(at: modified.addingTimeInterval(age))
                }
            case .partial:
                report.ages(at: modified.addingTimeInterval(age))
            }
        }
        report.sort()
        return report
    }

    /// Runs a pass once `firstImport` moved past `importGeneration` (the lease's first import pass ended, so what the
    /// inbox held is an intent by then), then after every change of `feed` to the outgoing work, until the calling task is
    /// cancelled. Between passes it sleeps on `time`'s continuous clock only until the first file the last pass kept
    /// unclaimed is `unclaimedAge` old (`StagedSweepReport.nextUnclaimed`), and without any clock while there is none. A
    /// pass that cannot read the store is logged, and the next runs at the next change or `retryAfterFailure` later.
    package func follow(feed: ChangeFeed, firstImport: WakeSignal, since importGeneration: Int, time: TimeSource) async {
        let changes = feed.subscribe([.outgoing])
        let changed = WakeSignal()
        let clock = OpenedClock.continuous(of: time)
        await withTrackedDiscardingTaskGroup(in: time.activity) { group in
            group.addTask("staging.sweep.changes") {
                for await _ in changes.wakeups {
                    _ = changes.drain()
                    changed.notify()
                }
            }
            await firstImport.wait(since: importGeneration)
            while !Task.isCancelled {
                let generation = changed.generation
                switch await passLogged(now: time.mac.now()) {
                case .some(let delay):
                    if case .cancelled = await clock.wait(until: clock.now.advanced(by: delay), or: changed, since: generation) {
                        group.cancelAll()
                        return
                    }
                case .none:
                    await changed.wait(since: generation)
                }
            }
            group.cancelAll()
        }
    }

    /// One pass whose failure is logged; how long until the next pass is due with no outgoing change, nil when none is.
    private func passLogged(now: ServerInstant) async -> Duration? {
        let date = Date(timeIntervalSince1970: Double(now.milliseconds) / 1_000)
        do {
            let report = try await sweep(now: date)
            let deleted = report.released.count + report.unclaimed.count
            if deleted > 0 {
                Log.media.info("staged files deleted: \(report.released.count, privacy: .public) released, \(report.unclaimed.count, privacy: .public) unclaimed")
            }
            return report.nextUnclaimed.map { next in .milliseconds(max(Int64(next.timeIntervalSince(date) * 1_000), 1_000)) }
        } catch {
            Log.media.error("the staged files could not be swept: \(cases: error)")
            return Self.retryAfterFailure
        }
    }

    /// Whether unclaimed files may go this pass: only while the inbox holds no command, since a command waiting there
    /// may name one; an inbox that cannot be read keeps them too.
    private func unclaimedPolicy() async -> UnclaimedPolicy {
        guard let waiting = try? await inbox.entries(from: .oldest, limit: 1) else {
            return .keep
        }
        return waiting.isEmpty ? .deleteOld : .keep
    }

    /// Deletes `entry`, recording `name` in `deleted` when it went.
    private static func remove(_ entry: StagingEntry, as name: String, into deleted: inout [String]) {
        if (try? FileManager.default.removeItem(at: entry.url)) != nil {
            deleted.append(name)
        }
    }

    /// The staging writer's files in `staging`, hidden partial files included.
    private static func entries(of staging: URL) -> [StagingEntry] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        return urls.compactMap { url in StagingEntryName(url.lastPathComponent).map { StagingEntry(url: url, name: $0) } }
    }

    /// The staged names live sends (failed ones included, until the user dismisses them), room photos and holds refer to.
    private static func referencedNames(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<String> {
        var names: Set<String> = []
        for bytes in try snapshot.query(StagingIntentQuery.live, NoBindings()) {
            guard let id = try? IntentID(bytes: bytes) else {
                continue
            }
            if case .found(let send) = try IntentRecords.payload(of: id, as: SendRoomEventKind.self, in: snapshot), case .files(let uploads) = send.media {
                names.insert(uploads.file.staged.name)
                switch uploads.thumbnail {
                case .file(let upload), .skipped(let upload): names.insert(upload.staged.name)
                case .none: break
                }
            }
            if case .found(let hold) = try IntentRecords.payload(of: id, as: StagedMediaKind.self, in: snapshot) {
                names.insert(hold.staged.name)
            }
            if case .found(let photo) = try IntentRecords.payload(of: id, as: SetRoomPhotoKind.self, in: snapshot) {
                names.insert(photo.command.image.name)
            }
        }
        return names
    }
}

/// What one pass of `StagedMediaSweep` did, by staged name, each list sorted.
package struct StagedSweepReport: Sendable, Equatable {
    /// Files a live intent refers to, now marked.
    package var kept: [String] = []
    /// Marked files no live intent refers to anymore, deleted.
    package var released: [String] = []
    /// Files nothing ever claimed and partial files, `unclaimedAge` old, deleted.
    package var unclaimed: [String] = []
    /// Files nothing claimed yet, kept while their send may still be on its way.
    package var waiting: [String] = []
    /// When the first file the pass kept unclaimed (or a partial one) becomes `unclaimedAge` old; nil when none will.
    package var nextUnclaimed: Date?

    /// An empty report.
    package init() {}

    /// Records that a kept file becomes old enough at `date`.
    mutating func ages(at date: Date) {
        nextUnclaimed = min(nextUnclaimed ?? date, date)
    }

    /// Sorts every list.
    mutating func sort() {
        kept.sort()
        released.sort()
        unclaimed.sort()
        waiting.sort()
    }
}

/// Whether a pass may delete files nothing claimed.
private enum UnclaimedPolicy: Sendable, Equatable {
    /// Those `unclaimedAge` old go.
    case deleteOld
    /// None goes: the inbox holds a command, or cannot be read.
    case keep
}

/// One file of the staging folder the staging writer made.
private struct StagingEntry {
    /// Its location.
    let url: URL
    /// What its name says it is.
    let name: StagingEntryName
}

/// The two names the staging writer gives a file.
private enum StagingEntryName {
    /// A finished file, by its name.
    case staged(String)
    /// A file being written, by the name it will get.
    case partial(String)

    /// The name `file` is, or nil when the staging writer never makes it.
    init?(_ file: String) {
        if Self.isStagedName(file) {
            self = .staged(file)
        } else if file.hasPrefix("."), file.hasSuffix(".partial"), case let inner = String(file.dropFirst().dropLast(".partial".count)),
            Self.isStagedName(inner)
        {
            self = .partial(file)
        } else {
            return nil
        }
    }

    /// Whether `name` is 32 lower-case hexadecimal digits (`RandomName`).
    private static func isStagedName(_ name: String) -> Bool {
        name.utf8.count == 32 && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// The intents that may refer to staged files: sends, room photos and holds that are not succeeded or cancelled.
enum StagingIntentQuery: StoreQuery {
    /// Live and failed rows of the three kinds.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "SELECT intent_id FROM intent WHERE kind IN ('sync.sendRoomEvent', 'sync.setRoomPhoto', 'sync.stagedMedia') AND state NOT IN (4, 6)"
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
