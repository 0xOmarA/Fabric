package import CryptoKit
internal import Foundation
internal import SQLite3
internal import Synchronization

/// The key of one sealed file under one key generation (DC 2.8.3): 32 bytes derived from the account's sealing key for
/// `searchPages(generation:)`, and the key of the WAL checksum mask derived from it. Unloggable: an empty mirror and no
/// printable conformance; its bytes stay inside CryptoKit's `SymmetricKey`.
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
    /// The HMAC-SHA256 key of the WAL checksum mask (DC 2.8.6).
    let mask: SymmetricKey
    /// `HMAC-SHA256(key, "fabric.search-pages.fingerprint")`: tells two keys apart without comparing their bytes.
    let fingerprint: [UInt8]

    /// The page key `key` of `generation`; FabricStore makes it from `derivedKey(.searchPages(generation:))`.
    package init(key: SymmetricKey, generation: UInt32) {
        self.generation = generation
        pages = key
        mask = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Array("fabric.search-pages.checksum-mask.v1".utf8), outputByteCount: 32)
        fingerprint = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.search-pages.fingerprint".utf8), using: key))
    }

    /// Whether `firstPage`, the first 4096 bytes of a database file, opens under this key as page 1: how the owner
    /// tells which generation a file is under after a key change was cut short (DC 2.8.9).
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

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the layer did for one sealed file since it was registered (DC 2.8.12 counted cost). Every count is exact.
package struct SealedPageWork: Sendable, Equatable {
    /// Pages sealed: one per page written to the database file, one per WAL frame written.
    package var pagesSealed: Int64 = 0
    /// Pages opened: one per page read from the disk (a page in SQLite's cache is not read).
    package var pagesOpened: Int64 = 0
    /// Reads the layer asked of the file below it.
    package var baseReads: Int64 = 0
    /// Writes the layer asked of the file below it.
    package var baseWrites: Int64 = 0
    /// Pages that did not open: a wrong key, a changed bit, a page out of place, a torn frame.
    package var authenticationFailures: Int64 = 0
    /// Writes refused because they would put page content where it may not go (a journal's page record, a write that
    /// does not cover whole pages or frames, a page 1 without the sealed layout).
    package var refusedWrites: Int64 = 0
    /// Writes refused because the key's write budget is spent (DC 2.8.4).
    package var budgetRefusals: Int64 = 0

    /// No work.
    package init() {}
}

/// Where a file stands against its key's budget of sealed writes (DC 2.8.4).
package enum SealedWriteState: Sendable, Equatable {
    /// Fewer than 2^31 sealed writes under this key.
    case withinBudget
    /// 2^31 or more: the owner starts a key change (DC 2.8.9); writes still go on.
    case keyChangeDue
    /// 3 × 2^30: the layer refuses every further sealed write; reads go on, search says it is rebuilding.
    case exhausted
}

/// The write budget of one key: random 96-bit nonces stay below a 2^-35 chance of any repeat up to 2^31 writes
/// (DC 2.8.4); the layer refuses writes at 3 × 2^30, leaving 2^30 writes for what crashes kept from the stored count.
package enum SealedWriteBudget {
    /// Sealed writes at which a key change is due.
    package static let keyChangeAt: UInt64 = 1 << 31
    /// Sealed writes at which the layer refuses further writes.
    package static let refusedAt: UInt64 = 3 << 30

    /// The state after `total` sealed writes.
    package static func state(after total: UInt64) -> SealedWriteState {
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
    /// The WAL file's header.
    static let walHeader = 32
    /// A WAL frame's header.
    static let frameHeader = 24
    /// A WAL frame: header and page.
    static let frame = frameHeader + pageSize
    /// Where the two checksum words lie in a frame header.
    static let checksum = 16..<24

    /// Whether `page`, an opened page 1, says page size 4096 and 28 reserved bytes (header bytes 16-17 and 20).
    static func isSealedLayout(firstPage page: [UInt8]) -> Bool {
        page.count == pageSize && page[16] == 0x10 && page[17] == 0x00 && page[20] == UInt8(reserve)
    }

    /// The big-endian 32-bit number at `offset` of `bytes`.
    static func number(in bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset ..< offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}

/// Which file of a sealed database a handle is (DC 2.8.6).
enum SealedRole: UInt8, Sendable {
    /// The database file: every page sealed.
    case database = 1
    /// The WAL: frame pages sealed, checksums masked.
    case wal = 2
    /// The rollback journal: headers only, page records refused.
    case journal = 3
}

/// AES-256-GCM over one page with its associated data (DC 2.8.2, 2.8.5).
struct PageCipher {
    /// The key.
    let key: PageKey

    /// The associated data: `"fabric.search-pages.v1" ‖ generation ‖ role ‖ page number`.
    func associatedData(role: SealedRole, number: UInt32) -> [UInt8] {
        Array("fabric.search-pages.v1".utf8) + Self.bigEndian(key.generation) + [role.rawValue] + Self.bigEndian(number)
    }

    /// `plain` (one page; its reserved bytes are ignored) sealed as page `number` of `role` under a fresh random nonce,
    /// with the nonce; nil only if CryptoKit refuses, which it does not for a key of 32 bytes.
    func seal(_ plain: [UInt8], role: SealedRole, number: UInt32) -> (page: [UInt8], nonce: [UInt8])? {
        let body = plain[0 ..< SealedLayout.body]
        guard
            let box = try? AES.GCM.seal(
                body, using: key.pages, nonce: AES.GCM.Nonce(), authenticating: associatedData(role: role, number: number))
        else {
            return nil
        }
        let nonce = Array(box.nonce)
        return (Array(box.ciphertext) + nonce + Array(box.tag), nonce)
    }

    /// The opened page `number` of `role` (its reserved bytes zero), or nil when it does not authenticate.
    func open(_ sealed: [UInt8], role: SealedRole, number: UInt32) -> [UInt8]? {
        guard sealed.count == SealedLayout.pageSize,
            let nonce = try? AES.GCM.Nonce(data: sealed[SealedLayout.body ..< SealedLayout.body + SealedLayout.nonceSize]),
            let box = try? AES.GCM.SealedBox(
                nonce: nonce, ciphertext: sealed[0 ..< SealedLayout.body],
                tag: sealed[SealedLayout.body + SealedLayout.nonceSize ..< SealedLayout.pageSize]),
            let opened = try? AES.GCM.open(box, using: key.pages, authenticating: associatedData(role: role, number: number))
        else {
            return nil
        }
        return Array(opened) + [UInt8](repeating: 0, count: SealedLayout.reserve)
    }

    /// The 8-byte mask of a frame's checksum words: `HMAC-SHA256(mask key, nonce of the frame's page)[0..<8]`.
    func checksumMask(nonce: some Collection<UInt8>) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: Array(nonce), using: key.mask).prefix(8))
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
    /// Forward SQLite's bytes unchanged (a journal's header).
    case forward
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
    /// `SQLITE_IOERR_DATA`: a page that does not open.
    static let data = SQLITE_IOERR | (32 << 8)
}

/// One file registered sealed: its path, key, budget and work, and the page and frame arithmetic of DC 2.8.
package final class SealedFile: Sendable {
    /// The resolved path SQLite opens it by.
    let path: String
    /// The key.
    let key: PageKey
    /// The sealed writes under this key before this registration (the owner's stored count).
    let sealedBefore: UInt64
    /// The work since registration.
    private let counters: Mutex<SealedPageWork>

    /// A registration of `path` under `key`, `sealedBefore` writes already spent.
    init(path: String, key: PageKey, sealedBefore: UInt64) {
        self.path = path
        self.key = key
        self.sealedBefore = sealedBefore
        counters = Mutex(SealedPageWork())
    }

    /// The work since registration.
    var work: SealedPageWork { counters.withLock { $0 } }

    /// The file's state against its key's budget.
    var writeState: SealedWriteState {
        SealedWriteBudget.state(after: sealedBefore &+ UInt64(clamping: work.pagesSealed))
    }

    /// Adds to the work.
    private func count(_ change: (inout SealedPageWork) -> Void) {
        counters.withLock { change(&$0) }
    }

    /// Reserves `pages` sealed writes, or refuses when they would pass the budget (DC 2.8.4).
    private func reserve(_ pages: Int) -> Bool {
        counters.withLock { work in
            let total = sealedBefore &+ UInt64(clamping: work.pagesSealed) &+ UInt64(clamping: pages)
            guard total <= SealedWriteBudget.refusedAt else {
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

    // MARK: Reads

    /// The bytes SQLite reads at `offset` of the file of `role`, and the code.
    func read(role: SealedRole, offset: Int64, count: Int, base: BaseFile) -> BaseRead {
        switch role {
        case .database: readDatabase(offset: offset, count: count, base: base)
        case .wal: readLog(offset: offset, count: count, base: base)
        case .journal: baseRead(base, at: offset, count: count)
        }
    }

    /// A database read: every page it touches read whole and opened; any page that does not open, a torn page or a
    /// read past the end of a non-empty file is `SQLITE_IOERR_DATA` (DC 2.8.7).
    private func readDatabase(offset: Int64, count: Int, base: BaseFile) -> BaseRead {
        let size = Int64(SealedLayout.pageSize)
        guard count > 0, offset >= 0 else {
            return BaseRead(bytes: [UInt8](repeating: 0, count: max(count, 0)), code: SQLITE_OK)
        }
        let first = offset / size
        let last = (offset + Int64(count) - 1) / size
        var raw = baseRead(base, at: first * size, count: Int((last - first + 1) * size))
        defer { SealedBuffer.wipe(&raw.bytes) }
        let zeros = [UInt8](repeating: 0, count: count)
        if raw.code == SealedCode.shortRead {
            // An empty file is a new database, which SQLite reads as zeros; any other short read is a truncation.
            if base.size() == 0 {
                return BaseRead(bytes: zeros, code: SealedCode.shortRead)
            }
            self.count { $0.authenticationFailures += 1 }
            return BaseRead(bytes: zeros, code: SealedCode.data)
        }
        guard raw.code == SQLITE_OK else {
            return BaseRead(bytes: zeros, code: raw.code)
        }
        var out = zeros
        let cipher = PageCipher(key: key)
        for page in first ... last {
            let start = Int(page - first) * SealedLayout.pageSize
            let sealed = Array(raw.bytes[start ..< start + SealedLayout.pageSize])
            guard var plain = cipher.open(sealed, role: .database, number: UInt32(truncatingIfNeeded: page + 1)),
                page != 0 || SealedLayout.isSealedLayout(firstPage: plain)
            else {
                self.count { $0.authenticationFailures += 1 }
                SealedBuffer.wipe(&out)
                return BaseRead(bytes: zeros, code: SealedCode.data)
            }
            self.count { $0.pagesOpened += 1 }
            Self.place(plain, at: page * size, into: &out, readAt: offset)
            SealedBuffer.wipe(&plain)
        }
        return BaseRead(bytes: out, code: SQLITE_OK)
    }

    /// A WAL read: the file header as it is; each frame touched read whole, its page opened when asked for, its
    /// checksum words unmasked when asked for. A page that does not open reads as zeros when the read is of the whole
    /// frame (recovery, which then ends the log there) and is `SQLITE_IOERR_DATA` otherwise (DC 2.8.7).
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
                    self.count { $0.authenticationFailures += 1 }
                    SealedBuffer.wipe(&out)
                    return BaseRead(bytes: [UInt8](repeating: 0, count: count), code: SealedCode.data)
                }
            }
            if opened {
                let mask = cipher.checksumMask(nonce: sealed[SealedLayout.body ..< SealedLayout.body + SealedLayout.nonceSize])
                for (index, byte) in zip(SealedLayout.checksum, mask) {
                    frameHeader[index] ^= byte
                }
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
        out.replaceSubrange(
            Int(low - readAt) ..< Int(high - readAt), with: bytes[Int(low - at) ..< Int(high - at)])
    }

    // MARK: Writes

    /// What the layer writes for SQLite's write of `bytes` at `offset` of the file of `role`.
    func write(role: SealedRole, offset: Int64, bytes: [UInt8], base: BaseFile) -> SealedWritePlan {
        switch role {
        case .database: writeDatabase(offset: offset, bytes: bytes)
        case .wal: writeLog(offset: offset, bytes: bytes, base: base)
        case .journal: writeJournal(bytes: bytes)
        }
    }

    /// A journal write: a header or an update of one (under a page in size) goes through; a page record is refused,
    /// so no journal of a sealed file ever holds page content (DC 2.8.6).
    private func writeJournal(bytes: [UInt8]) -> SealedWritePlan {
        guard bytes.count < SealedLayout.pageSize else {
            count { $0.refusedWrites += 1 }
            return .refuse(SealedCode.write)
        }
        count { $0.baseWrites += 1 }
        return .forward
    }

    /// A database write: whole pages only, each sealed at its page number.
    private func writeDatabase(offset: Int64, bytes: [UInt8]) -> SealedWritePlan {
        let size = SealedLayout.pageSize
        guard offset >= 0, offset % Int64(size) == 0, !bytes.isEmpty, bytes.count % size == 0 else {
            count { $0.refusedWrites += 1 }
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
                count { $0.refusedWrites += 1 }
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

    /// A WAL write: the file header as it is; every frame it touches must be covered whole, or exactly in its header,
    /// or exactly in its page. A whole frame is sealed with the checksum masked; a header or page alone is completed
    /// from the frame on disk and the whole frame written again under a fresh nonce, so every masked checksum has a
    /// nonce of its own (DC 2.8.6).
    private func writeLog(offset: Int64, bytes: [UInt8], base: BaseFile) -> SealedWritePlan {
        let end = offset + Int64(bytes.count)
        let header = Int64(SealedLayout.walHeader)
        let frameSize = Int64(SealedLayout.frame)
        var plan: [(offset: Int64, bytes: [UInt8])] = []
        if offset < header {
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
            let sealed: [UInt8]?
            if offset <= start && end >= start + frameSize {
                let at = Int(start - offset)
                sealed = sealFrame(
                    header: Array(bytes[at ..< at + SealedLayout.frameHeader]),
                    page: Array(bytes[at + SealedLayout.frameHeader ..< at + SealedLayout.frame]))
            } else if offset == start && end == pageStart {
                sealed = resealFrame(at: start, header: bytes, page: nil, base: base)
            } else if offset == pageStart && end == start + frameSize {
                sealed = resealFrame(at: start, header: nil, page: bytes, base: base)
            } else {
                sealed = nil
            }
            guard let sealed else {
                count { $0.refusedWrites += 1 }
                return .refuse(SealedCode.write)
            }
            frames.append((start, sealed))
        }
        let whole = offset >= header && frames.first?.offset == offset
            && frames.last.map { $0.offset + frameSize == end } == true
        if whole {
            plan.append((offset, frames.flatMap(\.bytes)))
        } else {
            plan += frames
        }
        count {
            $0.pagesSealed += Int64(frames.count)
            $0.baseWrites += Int64(plan.count)
        }
        return .writes(plan)
    }

    /// A whole frame sealed: the page under a fresh nonce at the page number of its header, the checksum words masked.
    private func sealFrame(header: [UInt8], page: [UInt8]) -> [UInt8]? {
        var plain = page
        defer { SealedBuffer.wipe(&plain) }
        let number = SealedLayout.number(in: header, at: 0)
        let cipher = PageCipher(key: key)
        guard number != 1 || SealedLayout.isSealedLayout(firstPage: plain),
            let sealed = cipher.seal(plain, role: .wal, number: number)
        else {
            return nil
        }
        var masked = header
        for (index, byte) in zip(SealedLayout.checksum, cipher.checksumMask(nonce: sealed.nonce)) {
            masked[index] ^= byte
        }
        return masked + sealed.page
    }

    /// A frame written again around SQLite's new header or new page, the other half taken from the frame on disk: the
    /// old page opened (a page that does not open refuses the write), or the old header unmasked.
    private func resealFrame(at start: Int64, header: [UInt8]?, page: [UInt8]?, base: BaseFile) -> [UInt8]? {
        var old = baseRead(base, at: start, count: SealedLayout.frame)
        defer { SealedBuffer.wipe(&old.bytes) }
        guard old.code == SQLITE_OK else {
            return nil
        }
        let cipher = PageCipher(key: key)
        let oldSealed = Array(old.bytes[SealedLayout.frameHeader ..< SealedLayout.frame])
        if let header {
            let number = SealedLayout.number(in: header, at: 0)
            guard var plain = cipher.open(oldSealed, role: .wal, number: number) else {
                count { $0.authenticationFailures += 1 }
                return nil
            }
            defer { SealedBuffer.wipe(&plain) }
            count { $0.pagesOpened += 1 }
            return sealFrame(header: header, page: plain)
        }
        guard let page else {
            return nil
        }
        var oldHeader = Array(old.bytes[0 ..< SealedLayout.frameHeader])
        let oldNonce = oldSealed[SealedLayout.body ..< SealedLayout.body + SealedLayout.nonceSize]
        for (index, byte) in zip(SealedLayout.checksum, cipher.checksumMask(nonce: oldNonce)) {
            oldHeader[index] ^= byte
        }
        return sealFrame(header: oldHeader, page: page)
    }
}
