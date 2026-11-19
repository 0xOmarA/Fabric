package import CryptoKit
internal import Foundation
internal import SQLite3
internal import Synchronization

/// The key of exactly one sealed file (DC 2.8.3): 32 bytes derived from the account's sealing key for
/// `searchPages(generation:salt:)`, the generation bound into every page's associated data, and the key of the WAL
/// checksum mask derived from it. Unloggable: an empty mirror and no printable conformance; its bytes stay inside
/// CryptoKit's `SymmetricKey`.
///
/// ```swift
/// let key = PageKey(key: SymmetricKey(size: .bits256), generation: 1)
/// try SealedPageVFS.register(file: url, key: key, sealedBefore: 0)
/// ```
package struct PageKey: Sendable, CustomReflectable {
    /// The key generation, bound into every page's associated data.
    package let generation: UInt32
    /// The AES-256-GCM key of the pages.
    let pages: SymmetricKey
    /// `K_mask = HKDF-SHA256(page key, "fabric.search-pages.checksum-mask.v1")`, the HMAC key of the WAL checksum mask
    /// and of nothing else (DC 2.8.6).
    let mask: SymmetricKey
    /// `HMAC-SHA256(key, "fabric.search-pages.fingerprint")`: tells two keys apart without comparing their bytes.
    let fingerprint: [UInt8]

    /// The page key `key` of `generation`; FabricStore makes it from `derivedKey(.searchPages(generation:salt:))`.
    package init(key: SymmetricKey, generation: UInt32) {
        self.generation = generation
        pages = key
        mask = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Array("fabric.search-pages.checksum-mask.v1".utf8), outputByteCount: 32)
        fingerprint = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.search-pages.fingerprint".utf8), using: key))
    }

    /// Whether `firstPage`, the first 4096 bytes of a database file, opens under this key as page 1 with the sealed
    /// layout: how the owner tells which key a file is under without opening it through SQLite (DC 2.8.7, 2.8.9).
    package func opensFirstPage(_ firstPage: [UInt8]) -> Bool {
        guard firstPage.count == SealedLayout.pageSize else {
            return false
        }
        guard var plain = PageCipher(key: self).open(firstPage, role: .database, number: 1) else {
            return false
        }
        defer { SealedBuffer.wipe(&plain) }
        return SealedLayout.isSealedLayout(firstPage: plain)
    }

    /// Whether the database file at `path` is sealed under this key: its page 1 opens, or, when page 1 there does not
    /// (torn by a power cut during a checkpoint, while the WAL still holds it), a copy of page 1 in the WAL beside it
    /// does (DC 2.8.7).
    package func opensFile(at path: String) -> Bool {
        if let handle = FileHandle(forReadingAtPath: path), let data = try? handle.read(upToCount: SealedLayout.pageSize),
            data.count == SealedLayout.pageSize, opensFirstPage(Array(data))
        {
            try? handle.close()
            return true
        }
        guard var copy = SealedLog.newestFirstPage(besideDatabase: path, key: self) else {
            return false
        }
        SealedBuffer.wipe(&copy)
        return true
    }

    /// Whether `fingerprint` names the same key bytes and generation as this key.
    func sameKey(as other: PageKey) -> Bool {
        generation == other.generation && fingerprint == other.fingerprint
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the layer did for one sealed file since it was registered (DC 2.8.12 counted cost). Every count is exact.
package struct SealedPageWork: Sendable, Equatable {
    /// Pages sealed: one per page written to the database file, one per WAL frame page written.
    package var pagesSealed: Int64 = 0
    /// Pages opened: one per page read from the disk (a page in SQLite's cache is not read).
    package var pagesOpened: Int64 = 0
    /// Reads the layer asked of the file below it.
    package var baseReads: Int64 = 0
    /// Writes the layer asked of the file below it.
    package var baseWrites: Int64 = 0
    /// Pages that did not open: a wrong key, a changed bit, a page out of place, a torn frame in recovery.
    package var authenticationFailures: Int64 = 0
    /// Writes refused because they would put page content where it may not go (a write that does not cover whole
    /// pages or frames, a page 1 without the sealed layout) or because the file is closed to changes.
    package var refusedWrites: Int64 = 0
    /// Writes refused because the key's write budget is spent (DC 2.8.4).
    package var budgetRefusals: Int64 = 0
    /// Rollback journals found beside the file at its open and deleted unread (DC 2.8.6).
    package var journalsDeleted: Int64 = 0
    /// Opens the layer refused that name this file (its journal, a name that is not the file's own); nameless and
    /// temporary opens name no file and are counted only process-wide (`SealedPageVFS.refusedOpens`).
    package var refusedOpens: Int64 = 0

    /// No work.
    package init() {}
}

/// Where a file stands against its key's budget of sealed writes (DC 2.8.4).
package enum SealedWriteState: Sendable, Equatable {
    /// Below `keyChangeAt`.
    case withinBudget
    /// At or past `keyChangeAt`: the owner starts a key change (DC 2.8.9); writes still go on.
    case keyChangeDue
    /// At `refusedAt`: the layer refuses every further sealed write; reads go on, search says it is rebuilding.
    case exhausted
}

/// The write budget of one key (DC 2.8.4): random 96-bit nonces stay below a 2^-35 chance of any repeat up to 2^31
/// writes; the layer refuses writes at 3 × 2^30, which leaves 2^30 writes for what crashes kept from the stored count.
package struct SealedWriteBudget: Sendable, Equatable {
    /// Sealed writes at which a key change is due.
    package let keyChangeAt: UInt64
    /// Sealed writes at which the layer refuses further writes.
    package let refusedAt: UInt64

    /// The budget of every production file.
    package static let standard = SealedWriteBudget(keyChangeAt: 1 << 31, refusedAt: 3 << 30)

    /// A budget with these thresholds (a test injects small ones).
    package init(keyChangeAt: UInt64, refusedAt: UInt64) {
        self.keyChangeAt = keyChangeAt
        self.refusedAt = refusedAt
    }

    /// The state after `total` sealed writes.
    package func state(after total: UInt64) -> SealedWriteState {
        if total >= refusedAt {
            .exhausted
        } else if total >= keyChangeAt {
            .keyChangeDue
        } else {
            .withinBudget
        }
    }
}

/// Why a file could not be registered with the layer.
package enum SealedPageRegistrationError: Error, Sendable, Equatable {
    /// The path is registered already, sealed under another key or in clear; `forget` it first.
    case registeredDifferently(path: String)
    /// The sealed path is a symbolic link, not a regular file, has more than one link, or is the same file as a
    /// registered store file (DC 2.8.6, finding 1).
    case notOwnFile(path: String)
    /// The layer could not be installed in SQLite.
    case installationFailed(code: Int32)
}

/// The fixed layout of a sealed file (DC 2.8.1).
enum SealedLayout {
    /// The page size.
    static let pageSize = 4096
    /// The bytes every page reserves at its end: the nonce and the tag.
    static let reserve = 28
    /// The sealed body of a page.
    static let body = pageSize - reserve
    /// The nonce's size.
    static let nonceSize = 12
    /// Where a page's nonce lies.
    static let nonce = body ..< body + nonceSize
    /// The WAL file's header.
    static let walHeader = 32
    /// A WAL frame's header.
    static let frameHeader = 24
    /// A WAL frame: header and page.
    static let frame = frameHeader + pageSize
    /// Where the two checksum words lie in a frame header.
    static let checksum = 16 ..< 24

    /// Whether `page`, an opened page 1, says page size 4096 and 28 reserved bytes (header bytes 16-17 and 20).
    static func isSealedLayout(firstPage page: [UInt8]) -> Bool {
        page.count == pageSize && page[16] == 0x10 && page[17] == 0x00 && page[20] == UInt8(reserve)
    }

    /// The big-endian 32-bit number at `offset` of `bytes`.
    static func number(in bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset ..< offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}

/// Which file of a sealed database a handle is (DC 2.8.6). A rollback journal is never opened.
enum SealedRole: UInt8, Sendable {
    /// The database file: every page sealed.
    case database = 1
    /// The WAL: frame pages sealed, checksums masked.
    case wal = 2
}

/// AES-256-GCM over one page with its associated data (DC 2.8.2, 2.8.5), and the checksum mask (2.8.6).
struct PageCipher {
    /// The key.
    let key: PageKey

    /// The associated data: `"fabric.search-pages.v1" ‖ generation ‖ role ‖ page number`.
    func associatedData(role: SealedRole, number: UInt32) -> [UInt8] {
        Array("fabric.search-pages.v1".utf8) + Self.bigEndian(key.generation) + [role.rawValue] + Self.bigEndian(number)
    }

    /// `plain` (one page; its reserved bytes are ignored) sealed as page `number` of `role` under `nonce`, or a fresh
    /// random nonce when none is given, with the nonce; nil only if CryptoKit refuses.
    func seal(_ plain: [UInt8], role: SealedRole, number: UInt32, nonce: [UInt8]? = nil) -> (page: [UInt8], nonce: [UInt8])? {
        let chosen: AES.GCM.Nonce
        if let nonce {
            guard let given = try? AES.GCM.Nonce(data: nonce) else {
                return nil
            }
            chosen = given
        } else {
            chosen = AES.GCM.Nonce()
        }
        guard
            let box = try? AES.GCM.seal(
                plain[0 ..< SealedLayout.body], using: key.pages, nonce: chosen,
                authenticating: associatedData(role: role, number: number))
        else {
            return nil
        }
        let used = Array(box.nonce)
        return (Array(box.ciphertext) + used + Array(box.tag), used)
    }

    /// The opened page `number` of `role` (its reserved bytes zero), or nil when it does not authenticate.
    func open(_ sealed: [UInt8], role: SealedRole, number: UInt32) -> [UInt8]? {
        guard sealed.count == SealedLayout.pageSize,
            let nonce = try? AES.GCM.Nonce(data: sealed[SealedLayout.nonce]),
            let box = try? AES.GCM.SealedBox(
                nonce: nonce, ciphertext: sealed[0 ..< SealedLayout.body],
                tag: sealed[SealedLayout.body + SealedLayout.nonceSize ..< SealedLayout.pageSize]),
            let opened = try? AES.GCM.open(box, using: key.pages, authenticating: associatedData(role: role, number: number))
        else {
            return nil
        }
        return Array(opened) + [UInt8](repeating: 0, count: SealedLayout.reserve)
    }

    /// The 8-byte mask of a frame's checksum words: `HMAC-SHA256(K_mask, nonce of the frame's page)[0..<8]`.
    func checksumMask(nonce: some Collection<UInt8>) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: Array(nonce), using: key.mask).prefix(8))
    }

    /// `header` with its checksum words XORed with the mask of `nonce`: masks a clear header, unmasks a stored one.
    func toggleMask(_ header: [UInt8], nonce: some Collection<UInt8>) -> [UInt8] {
        var toggled = header
        for (index, byte) in zip(SealedLayout.checksum, checksumMask(nonce: nonce)) {
            toggled[index] ^= byte
        }
        return toggled
    }

    /// `value` as 4 big-endian bytes.
    static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
         UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
    }
}

/// A read of the file below the layer: `count` bytes, zero-filled past its end, and SQLite's code.
struct BaseRead {
    /// The bytes.
    var bytes: [UInt8]
    /// `SQLITE_OK`, `SQLITE_IOERR_SHORT_READ` or another I/O error.
    let code: Int32
}

/// The file below the layer, as the island lends it for one call.
struct BaseFile {
    /// Reads `count` bytes at `offset`.
    let read: (Int64, Int) -> BaseRead
    /// The file's size, nil when the file below cannot tell.
    let size: () -> Int64?
}

/// What the layer writes for one write SQLite asked.
enum SealedWritePlan {
    /// Write these bytes at these offsets, in order.
    case writes([(offset: Int64, bytes: [UInt8])])
    /// Refuse with this code.
    case refuse(Int32)
}

/// The result codes the layer answers with.
enum SealedCode {
    /// `SQLITE_IOERR_READ`.
    static let read = SQLITE_IOERR | (1 << 8)
    /// `SQLITE_IOERR_SHORT_READ`.
    static let shortRead = SQLITE_IOERR | (2 << 8)
    /// `SQLITE_IOERR_WRITE`.
    static let write = SQLITE_IOERR | (3 << 8)
    /// `SQLITE_IOERR_FSYNC`.
    static let sync = SQLITE_IOERR | (4 << 8)
    /// `SQLITE_IOERR_TRUNCATE`.
    static let truncate = SQLITE_IOERR | (6 << 8)
    /// `SQLITE_IOERR_DELETE`.
    static let delete = SQLITE_IOERR | (10 << 8)
    /// `SQLITE_IOERR_DATA`: a page that does not open.
    static let data = SQLITE_IOERR | (32 << 8)
}

/// What a file is on disk, from `lstat`: the identity checks of DC 2.8.6 (finding 1).
struct FileIdentity: Equatable {
    /// The device.
    let device: Int
    /// The inode.
    let inode: Int
    /// Hard links to it.
    let links: Int
    /// Whether the name itself is a regular file (not a link, not a folder).
    let regular: Bool

    /// The identity of the name `path` itself (a link is not followed); nil when nothing is there.
    static func of(_ path: String) -> FileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        return FileIdentity(
            device: (attributes[.systemNumber] as? Int) ?? -1, inode: (attributes[.systemFileNumber] as? Int) ?? -1,
            links: (attributes[.referenceCount] as? Int) ?? 0, regular: (attributes[.type] as? FileAttributeType) == .typeRegular)
    }

    /// Whether `path` is fit to be a sealed file: nothing there yet, or one regular file with a single link.
    static func ownFile(_ path: String) -> Bool {
        guard let identity = of(path) else {
            return true
        }
        return identity.regular && identity.links == 1
    }

    /// Whether `path` and `other` name the same file on disk (links followed).
    static func same(_ path: String, _ other: String) -> Bool {
        let first = URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
        let second = URL(filePath: other).resolvingSymlinksInPath().path(percentEncoded: false)
        guard let left = of(first), let right = of(second) else {
            return false
        }
        return left.device == right.device && left.inode == right.inode
    }
}

/// Reading the WAL beside a database file directly, for the rare paths where the database file's page 1 does not open.
enum SealedLog {
    /// The newest copy of page 1 in the WAL beside the database file at `path` that opens under `key` with the sealed
    /// layout, opened; nil when there is none. Frames are read in order while they carry the WAL header's salts.
    static func newestFirstPage(besideDatabase path: String, key: PageKey) -> [UInt8]? {
        guard let handle = FileHandle(forReadingAtPath: path + "-wal") else {
            return nil
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: SealedLayout.walHeader), header.count == SealedLayout.walHeader else {
            return nil
        }
        let salts = Array(header)[16 ..< 24]
        let cipher = PageCipher(key: key)
        var newest: [UInt8]?
        while let data = try? handle.read(upToCount: SealedLayout.frame), data.count == SealedLayout.frame {
            let frame = Array(data)
            guard Array(frame[8 ..< 16]) == Array(salts) else {
                break
            }
            if SealedLayout.number(in: frame, at: 0) == 1,
                let plain = cipher.open(Array(frame[SealedLayout.frameHeader...]), role: .wal, number: 1),
                SealedLayout.isSealedLayout(firstPage: plain)
            {
                if var previous = newest {
                    SealedBuffer.wipe(&previous)
                }
                newest = plain
            }
        }
        return newest
    }
}

/// A WAL frame whose header the layer wrote alone before its page (stock SQLite's order, DC 2.8.6): the clear
/// header and the nonce its checksum was masked with, which the page is sealed under when it arrives.
struct PendingFrame: Sendable {
    /// The frame header as SQLite wrote it.
    let header: [UInt8]
    /// The nonce chosen for the frame's page.
    let nonce: [UInt8]
}

/// One file registered sealed: its path, key, budget and work, whether it is closed to changes, and the page and frame
/// arithmetic of DC 2.8.
package final class SealedFile: Sendable {
    /// The resolved path SQLite opens it by.
    let path: String
    /// The key.
    let key: PageKey
    /// The sealed writes under this key before this registration's own (the owner's stored count, raised by a later
    /// registration under the same key that brings a higher one, never lowered; DC 2.8.4). Read and changed only under
    /// `counters`' lock.
    private let floor: Mutex<UInt64>
    /// The budget.
    let budget: SealedWriteBudget
    /// The work since registration.
    private let counters: Mutex<SealedPageWork>
    /// Whether a page failed to authenticate outside recovery, or the opening check failed: from then on the file and
    /// its WAL take no write, truncate, sync or deletion (DC 2.8.7, finding 4).
    private let closed = Atomic<Bool>(false)
    /// Frames whose header was written before their page, by offset in the WAL.
    private let pending = Mutex<[Int64: PendingFrame]>([:])
    /// Whether the layer hands every whole-frame write on as a header then a page, as stock SQLite writes them: the run
    /// of DC 2.8.12 that exercises that order on this build.
    private let splitsFrames = Atomic<Bool>(false)

    /// A registration of `path` under `key`, `sealedBefore` writes already spent.
    init(path: String, key: PageKey, sealedBefore: UInt64, budget: SealedWriteBudget) {
        self.path = path
        self.key = key
        floor = Mutex(sealedBefore)
        self.budget = budget
        counters = Mutex(SealedPageWork())
    }

    /// The work since registration.
    var work: SealedPageWork { counters.withLock { $0 } }

    /// The file's state against its key's budget.
    var writeState: SealedWriteState {
        budget.state(after: total)
    }

    /// The key's sealed writes as the layer knows them: the stored count it was given plus every page sealed since.
    var total: UInt64 {
        counters.withLock { work in floor.withLock { $0 } &+ UInt64(clamping: work.pagesSealed) }
    }

    /// A later registration under the same key brings the count `stored` (DC 2.8.4): the total becomes the larger of
    /// what it was and `stored`, so a higher stored count always takes effect and none ever lowers the total.
    func raiseCount(to stored: UInt64) {
        counters.withLock { work in
            let sealed = UInt64(clamping: work.pagesSealed)
            floor.withLock { current in
                if stored > current &+ sealed {
                    current = stored - sealed
                }
            }
        }
    }

    /// Whether the file is closed to changes (finding 4).
    var refusesChanges: Bool { closed.load(ordering: .sequentiallyConsistent) }

    /// Whether whole frames are handed on as header then page.
    var splitsFrameWrites: Bool {
        get { splitsFrames.load(ordering: .sequentiallyConsistent) }
        set { splitsFrames.store(newValue, ordering: .sequentiallyConsistent) }
    }

    /// Closes the file to changes and counts the page that did not open.
    func closeOnFailure() {
        count { $0.authenticationFailures += 1 }
        closed.store(true, ordering: .sequentiallyConsistent)
    }

    /// Counts a refused write.
    func countRefusedWrite() {
        count { $0.refusedWrites += 1 }
    }

    /// Counts a journal deleted unread.
    func countJournalDeleted() {
        count { $0.journalsDeleted += 1 }
    }

    /// Counts a refused open that named this file.
    func countRefusedOpen() {
        count { $0.refusedOpens += 1 }
    }

    /// Forgets every frame written header first: the WAL was truncated or restarted.
    func forgetPendingFrames() {
        pending.withLock { $0.removeAll() }
    }

    /// Adds to the work.
    private func count(_ change: (inout SealedPageWork) -> Void) {
        counters.withLock { change(&$0) }
    }

    /// Reserves `pages` sealed writes, or refuses when they would pass the budget (DC 2.8.4).
    private func reserve(_ pages: Int) -> Bool {
        counters.withLock { work in
            let total = floor.withLock { $0 } &+ UInt64(clamping: work.pagesSealed) &+ UInt64(clamping: pages)
            guard total <= budget.refusedAt else {
                work.budgetRefusals += 1
                return false
            }
            return true
        }
    }

    /// A base read, counted.
    private func baseRead(_ base: BaseFile, at offset: Int64, count: Int) -> BaseRead {
        self.count { $0.baseReads += 1 }
        return base.read(offset, count)
    }

    // MARK: Opening

    /// The check inside the open of the database file (DC 2.8.7, finding 4): page 1 must open under the key, or, while
    /// the database file has no pages, the WAL's first frame (`firstFrame`, the 4120 bytes after the WAL's header, nil
    /// when the WAL holds no frame). True when the file may be opened. A failure closes the file to changes.
    func admitsOpening(base: BaseFile, firstFrame: [UInt8]?) -> Bool {
        let size = base.size() ?? 0
        let cipher = PageCipher(key: key)
        if size >= Int64(SealedLayout.pageSize) {
            var page = baseRead(base, at: 0, count: SealedLayout.pageSize)
            defer { SealedBuffer.wipe(&page.bytes) }
            guard page.code == SQLITE_OK, var plain = cipher.open(page.bytes, role: .database, number: 1),
                SealedLayout.isSealedLayout(firstPage: plain)
            else {
                // Page 1 torn by a power cut during a checkpoint is still whole in the WAL; a wrong key opens neither.
                guard var copy = SealedLog.newestFirstPage(besideDatabase: path, key: key) else {
                    closeOnFailure()
                    return false
                }
                SealedBuffer.wipe(&copy)
                count { $0.pagesOpened += 1 }
                return true
            }
            SealedBuffer.wipe(&plain)
            count { $0.pagesOpened += 1 }
            return true
        }
        guard size == 0 else {
            closeOnFailure()
            return false
        }
        guard let firstFrame, firstFrame.count == SealedLayout.frame else {
            return true
        }
        let number = SealedLayout.number(in: firstFrame, at: 0)
        guard var plain = cipher.open(Array(firstFrame[SealedLayout.frameHeader...]), role: .wal, number: number) else {
            closeOnFailure()
            return false
        }
        SealedBuffer.wipe(&plain)
        count { $0.pagesOpened += 1 }
        return true
    }

    // MARK: Reads

    /// The bytes SQLite reads at `offset` of the file of `role`, and the code.
    func read(role: SealedRole, offset: Int64, count: Int, base: BaseFile) -> BaseRead {
        switch role {
        case .database: readDatabase(offset: offset, count: count, base: base)
        case .wal: readLog(offset: offset, count: count, base: base)
        }
    }

    /// A database read: every page it touches read whole and opened. A page wholly past the file's end reads as zeros
    /// with `SQLITE_IOERR_SHORT_READ`, as SQLite reads it from any file; a page that does not open or is only partly
    /// there (torn) is `SQLITE_IOERR_DATA` and closes the file to changes (DC 2.8.7).
    private func readDatabase(offset: Int64, count: Int, base: BaseFile) -> BaseRead {
        let size = Int64(SealedLayout.pageSize)
        let zeros = [UInt8](repeating: 0, count: max(count, 0))
        guard count > 0, offset >= 0 else {
            return BaseRead(bytes: zeros, code: SQLITE_OK)
        }
        let first = offset / size
        let last = (offset + Int64(count) - 1) / size
        var raw = baseRead(base, at: first * size, count: Int((last - first + 1) * size))
        defer { SealedBuffer.wipe(&raw.bytes) }
        guard raw.code == SQLITE_OK || raw.code == SealedCode.shortRead else {
            return BaseRead(bytes: zeros, code: raw.code)
        }
        // A short read: SQLite in WAL mode reads pages below its logical size that lie past the file's end and that no
        // frame holds, and takes zeros for them, as from any file (an empty file is a new database). So a page wholly past
        // the end reads as zeros with SQLITE_IOERR_SHORT_READ; a page only partly there is torn: SQLITE_IOERR_DATA.
        let fileSize = raw.code == SealedCode.shortRead ? (base.size() ?? 0) : Int64.max
        var code = SQLITE_OK
        var out = zeros
        let cipher = PageCipher(key: key)
        for page in first ... last {
            let pageStart = page * size
            if pageStart >= fileSize {
                code = SealedCode.shortRead
                continue
            }
            if pageStart + size > fileSize {
                closeOnFailure()
                SealedBuffer.wipe(&out)
                return BaseRead(bytes: zeros, code: SealedCode.data)
            }
            let start = Int(page - first) * SealedLayout.pageSize
            let sealed = Array(raw.bytes[start ..< start + SealedLayout.pageSize])
            let opened = cipher.open(sealed, role: .database, number: UInt32(truncatingIfNeeded: page + 1))
                .flatMap { page != 0 || SealedLayout.isSealedLayout(firstPage: $0) ? $0 : nil }
            // Page 1 torn in the database file during a checkpoint: SQLite reads it from the WAL, which holds it, except
            // for the header it reads at open, whose fields (page size, reserve, WAL) never change; it comes from the
            // WAL's newest copy (DC 2.8.7).
            guard var plain = opened ?? (page == 0 ? SealedLog.newestFirstPage(besideDatabase: path, key: key) : nil)
            else {
                closeOnFailure()
                SealedBuffer.wipe(&out)
                return BaseRead(bytes: zeros, code: SealedCode.data)
            }
            self.count { $0.pagesOpened += 1 }
            Self.place(plain, at: page * size, into: &out, readAt: offset)
            SealedBuffer.wipe(&plain)
        }
        return BaseRead(bytes: out, code: code)
    }

    /// A WAL read: the file header as it is; each frame touched read whole, its page opened when asked for, its
    /// checksum words unmasked when asked for. A page that does not open reads as zeros, its checksum still masked,
    /// when the read is of the whole frame (recovery, which then ends the log there); otherwise it is
    /// `SQLITE_IOERR_DATA` and closes the file to changes, so a checkpoint never copies it (DC 2.8.7).
    private func readLog(offset: Int64, count: Int, base: BaseFile) -> BaseRead {
        let end = offset + Int64(count)
        var out = [UInt8](repeating: 0, count: count)
        var code = SQLITE_OK
        let header = Int64(SealedLayout.walHeader)
        if offset < header {
            let part = baseRead(base, at: offset, count: Int(min(end, header) - offset))
            Self.place(part.bytes, at: offset, into: &out, readAt: offset)
            if part.code != SQLITE_OK {
                code = part.code
            }
        }
        guard end > header else {
            return BaseRead(bytes: out, code: code)
        }
        let frameSize = Int64(SealedLayout.frame)
        let firstFrame = (max(offset, header) - header) / frameSize
        let lastFrame = (end - 1 - header) / frameSize
        let cipher = PageCipher(key: key)
        for frame in firstFrame ... lastFrame {
            let start = header + frame * frameSize
            var raw = baseRead(base, at: start, count: SealedLayout.frame)
            defer { SealedBuffer.wipe(&raw.bytes) }
            if raw.code == SealedCode.shortRead {
                // Past the log's end: zeros, as SQLite reads them from any file.
                code = SealedCode.shortRead
                continue
            }
            guard raw.code == SQLITE_OK else {
                return BaseRead(bytes: [UInt8](repeating: 0, count: count), code: raw.code)
            }
            var frameHeader = Array(raw.bytes[0 ..< SealedLayout.frameHeader])
            let sealed = Array(raw.bytes[SealedLayout.frameHeader ..< SealedLayout.frame])
            let pageStart = start + Int64(SealedLayout.frameHeader)
            let wantsPage = offset < start + frameSize && end > pageStart
            let wholeFrame = offset <= start && end >= start + frameSize
            var opened = true
            if wantsPage {
                let number = SealedLayout.number(in: frameHeader, at: 0)
                if var plain = cipher.open(sealed, role: .wal, number: number) {
                    self.count { $0.pagesOpened += 1 }
                    Self.place(plain, at: pageStart, into: &out, readAt: offset)
                    SealedBuffer.wipe(&plain)
                } else if wholeFrame {
                    self.count { $0.authenticationFailures += 1 }
                    opened = false
                } else {
                    closeOnFailure()
                    SealedBuffer.wipe(&out)
                    return BaseRead(bytes: [UInt8](repeating: 0, count: count), code: SealedCode.data)
                }
            }
            if opened {
                frameHeader = cipher.toggleMask(frameHeader, nonce: sealed[SealedLayout.nonce])
            }
            if offset < pageStart {
                Self.place(frameHeader, at: start, into: &out, readAt: offset)
            }
        }
        return BaseRead(bytes: out, code: code)
    }

    /// Copies the part of `bytes` (which lie at file offset `at`) that falls inside the read of `out` at `readAt`.
    private static func place(_ bytes: [UInt8], at: Int64, into out: inout [UInt8], readAt: Int64) {
        let low = max(at, readAt)
        let high = min(at + Int64(bytes.count), readAt + Int64(out.count))
        guard low < high else {
            return
        }
        out.replaceSubrange(Int(low - readAt) ..< Int(high - readAt), with: bytes[Int(low - at) ..< Int(high - at)])
    }

    // MARK: Writes

    /// What the layer writes for SQLite's write of `bytes` at `offset` of the file of `role`.
    func write(role: SealedRole, offset: Int64, bytes: [UInt8], base: BaseFile) -> SealedWritePlan {
        guard !refusesChanges else {
            countRefusedWrite()
            return .refuse(SealedCode.write)
        }
        switch role {
        case .database:
            return writeDatabase(offset: offset, bytes: bytes)
        case .wal:
            guard splitsFrameWrites else {
                return writeLog(offset: offset, bytes: bytes, base: base)
            }
            var writes: [(offset: Int64, bytes: [UInt8])] = []
            for (at, part) in Self.headerThenPage(offset: offset, bytes: bytes) {
                switch writeLog(offset: at, bytes: part, base: base) {
                case .writes(let planned): writes += planned
                case .refuse(let code): return .refuse(code)
                }
            }
            return .writes(writes)
        }
    }

    /// `bytes` at `offset` cut at every frame's header and page boundary: whole frames arrive as stock SQLite writes
    /// them, a header then a page.
    static func headerThenPage(offset: Int64, bytes: [UInt8]) -> [(Int64, [UInt8])] {
        let header = Int64(SealedLayout.walHeader)
        var cuts: [Int64] = [offset, offset + Int64(bytes.count)]
        var frame = header
        while frame < offset + Int64(bytes.count) {
            for boundary in [frame, frame + Int64(SealedLayout.frameHeader)] where boundary > offset {
                cuts.append(boundary)
            }
            frame += Int64(SealedLayout.frame)
        }
        let points = Set(cuts.filter { $0 >= offset && $0 <= offset + Int64(bytes.count) }).sorted()
        return zip(points, points.dropFirst()).map { start, stop in
            (start, Array(bytes[Int(start - offset) ..< Int(stop - offset)]))
        }
    }

    /// A database write: whole pages only, each sealed at its page number.
    private func writeDatabase(offset: Int64, bytes: [UInt8]) -> SealedWritePlan {
        let size = SealedLayout.pageSize
        guard offset >= 0, offset % Int64(size) == 0, !bytes.isEmpty, bytes.count % size == 0 else {
            countRefusedWrite()
            return .refuse(SealedCode.write)
        }
        let pages = bytes.count / size
        guard reserve(pages) else {
            return .refuse(SealedCode.write)
        }
        let cipher = PageCipher(key: key)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for index in 0 ..< pages {
            let number = UInt32(truncatingIfNeeded: offset / Int64(size) + Int64(index) + 1)
            var plain = Array(bytes[index * size ..< (index + 1) * size])
            defer { SealedBuffer.wipe(&plain) }
            guard number != 1 || SealedLayout.isSealedLayout(firstPage: plain),
                let sealed = cipher.seal(plain, role: .database, number: number)
            else {
                countRefusedWrite()
                return .refuse(SealedCode.write)
            }
            out += sealed.page
        }
        count {
            $0.pagesSealed += Int64(pages)
            $0.baseWrites += 1
        }
        return .writes([(offset, out)])
    }

    /// A WAL write (DC 2.8.6, finding 10). The file header goes as it is. Each frame the write touches is:
    /// - covered whole: its page sealed under a fresh nonce, its checksum masked;
    /// - covered exactly in its header, with the page on disk opening under that header: the page sealed again under a
    ///   fresh nonce and the whole frame written (`walRewriteChecksums`);
    /// - covered exactly in its header, with no page there that opens: a nonce chosen now, the header masked with it
    ///   and written alone, the nonce remembered for the page (stock SQLite's header-first order);
    /// - covered exactly in its page, with a remembered nonce: the page sealed under it and written alone;
    /// - covered exactly in its page, without one: the header on disk unmasked, the page sealed under a fresh nonce,
    ///   the whole frame written (an in-place overwrite after a cache spill);
    /// - anything else: refused.
    private func writeLog(offset: Int64, bytes: [UInt8], base: BaseFile) -> SealedWritePlan {
        let end = offset + Int64(bytes.count)
        let header = Int64(SealedLayout.walHeader)
        let frameSize = Int64(SealedLayout.frame)
        var plan: [(offset: Int64, bytes: [UInt8])] = []
        if offset < header {
            if offset == 0 {
                forgetPendingFrames()
            }
            plan.append((offset, Array(bytes[0 ..< Int(min(end, header) - offset)])))
        }
        guard end > header else {
            count { $0.baseWrites += Int64(plan.count) }
            return .writes(plan)
        }
        let firstFrame = (max(offset, header) - header) / frameSize
        let lastFrame = (end - 1 - header) / frameSize
        guard reserve(Int(lastFrame - firstFrame + 1)) else {
            return .refuse(SealedCode.write)
        }
        var frames: [(offset: Int64, bytes: [UInt8])] = []
        for frame in firstFrame ... lastFrame {
            let start = header + frame * frameSize
            let pageStart = start + Int64(SealedLayout.frameHeader)
            let written: (offset: Int64, bytes: [UInt8])?
            if offset <= start && end >= start + frameSize {
                let at = Int(start - offset)
                written = sealFrame(
                    header: Array(bytes[at ..< at + SealedLayout.frameHeader]),
                    page: Array(bytes[at + SealedLayout.frameHeader ..< at + SealedLayout.frame]))
                    .map { (start, $0) }
            } else if offset == start && end == pageStart {
                written = headerAlone(at: start, header: bytes, base: base)
            } else if offset == pageStart && end == start + frameSize {
                written = pageAlone(at: start, page: bytes, base: base)
            } else {
                written = nil
            }
            guard let written else {
                countRefusedWrite()
                return .refuse(SealedCode.write)
            }
            frames.append(written)
        }
        let contiguous = zip(frames, frames.dropFirst()).allSatisfy { $0.offset + Int64($0.bytes.count) == $1.offset }
        if contiguous, let first = frames.first, plan.isEmpty || first.offset == header {
            plan.append((first.offset, frames.flatMap(\.bytes)))
        } else {
            plan += frames
        }
        let merged = plan.count == 2 && plan[0].offset + Int64(plan[0].bytes.count) == plan[1].offset
        if merged {
            plan = [(plan[0].offset, plan[0].bytes + plan[1].bytes)]
        }
        count {
            $0.pagesSealed += Int64(frames.count)
            $0.baseWrites += Int64(plan.count)
        }
        return .writes(plan)
    }

    /// A whole frame sealed: the page under `nonce` (a fresh one when nil) at the page number of its header, the
    /// checksum words masked with that nonce.
    private func sealFrame(header: [UInt8], page: [UInt8], nonce: [UInt8]? = nil) -> [UInt8]? {
        guard let sealed = sealPage(header: header, page: page, nonce: nonce) else {
            return nil
        }
        return PageCipher(key: key).toggleMask(header, nonce: sealed.nonce) + sealed.page
    }

    /// The frame page sealed at its header's page number, refusing a page 1 without the sealed layout.
    private func sealPage(header: [UInt8], page: [UInt8], nonce: [UInt8]?) -> (page: [UInt8], nonce: [UInt8])? {
        var plain = page
        defer { SealedBuffer.wipe(&plain) }
        let number = SealedLayout.number(in: header, at: 0)
        guard number != 1 || SealedLayout.isSealedLayout(firstPage: plain) else {
            return nil
        }
        return PageCipher(key: key).seal(plain, role: .wal, number: number, nonce: nonce)
    }

    /// A header written alone at the frame at `start`.
    private func headerAlone(at start: Int64, header: [UInt8], base: BaseFile) -> (offset: Int64, bytes: [UInt8])? {
        let cipher = PageCipher(key: key)
        var old = baseRead(base, at: start, count: SealedLayout.frame)
        defer { SealedBuffer.wipe(&old.bytes) }
        let number = SealedLayout.number(in: header, at: 0)
        if old.code == SQLITE_OK,
            var plain = cipher.open(Array(old.bytes[SealedLayout.frameHeader...]), role: .wal, number: number)
        {
            defer { SealedBuffer.wipe(&plain) }
            count { $0.pagesOpened += 1 }
            return sealFrame(header: header, page: plain).map { (start, $0) }
        }
        let nonce = Array(AES.GCM.Nonce())
        pending.withLock { $0[start] = PendingFrame(header: header, nonce: nonce) }
        return (start, cipher.toggleMask(header, nonce: nonce))
    }

    /// A page written alone at the frame at `start`.
    private func pageAlone(at start: Int64, page: [UInt8], base: BaseFile) -> (offset: Int64, bytes: [UInt8])? {
        if let remembered = pending.withLock({ $0.removeValue(forKey: start) }) {
            return sealPage(header: remembered.header, page: page, nonce: remembered.nonce)
                .map { (start + Int64(SealedLayout.frameHeader), $0.page) }
        }
        var old = baseRead(base, at: start, count: SealedLayout.frame)
        defer { SealedBuffer.wipe(&old.bytes) }
        guard old.code == SQLITE_OK else {
            return nil
        }
        let oldNonce = old.bytes[SealedLayout.frameHeader + SealedLayout.body ..< SealedLayout.frameHeader + SealedLayout.body + 12]
        let header = PageCipher(key: key).toggleMask(Array(old.bytes[0 ..< SealedLayout.frameHeader]), nonce: oldNonce)
        return sealFrame(header: header, page: page).map { (start, $0) }
    }
}
