internal import CryptoKit
internal import Darwin
internal import FabricNet
internal import Foundation
internal import Synchronization

protocol UpdateFetching: Sendable {
    func download(_ offer: UpdateOffer, into directory: URL, manual: Bool,
                  progress: @escaping @Sendable (Int64) throws -> Void) async throws -> URL
}

struct UpdateDownload: UpdateFetching {
    let transport: UpdateHTTP
    let clock: UpdateClock

    init(transport: UpdateHTTP = UpdateHTTP(), clock: UpdateClock) {
        self.transport = transport
        self.clock = clock
    }

    func download(_ offer: UpdateOffer, into directory: URL, manual: Bool,
                  progress: @escaping @Sendable (Int64) throws -> Void) async throws -> URL {
        try UpdateFiles.makePrivateDirectory(directory)
        let file = directory.appending(path: "installer.dmg")
        let metadata = directory.appending(path: "partial.json")
        let saved = try? UpdateFiles.read(metadata, as: PartialUpdate.self, limit: 4096)
        let offset = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if offset == offer.identity.size, saved?.identity == offer.identity,
           try Self.verify(file, identity: offer.identity) { return file }
        let valid = saved?.identity == offer.identity && saved?.modified ?? .distantPast > clock.wall().addingTimeInterval(-604_800)
        let canResume = valid && offset > 0 && offset < offer.identity.size && saved?.validator != nil
        if !canResume {
            try? FileManager.default.removeItem(at: metadata)
            try? FileManager.default.removeItem(at: file)
        }
        let descriptor = unsafe open(file.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw UpdateProblem.insufficientSpace }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size == (canResume ? offset : 0) else {
            throw UpdateProblem.invalidDownload
        }
        let transfer = UpdateTransfer(offer: offer, handle: handle, metadata: metadata, clock: clock,
                                      offset: canResume ? offset : 0, validator: canResume ? saved?.validator : nil, progress: progress)
        let redirects = UpdateAssetRedirects()
        var request = URLRequest(url: offer.asset, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Fabric-Software-Updates", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if canResume {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            request.setValue(saved?.validator, forHTTPHeaderField: "If-Range")
        }
        do {
            try await transport.stream(request, unmeteredOnly: !manual, timeout: 3600,
                                       redirect: { redirects.allow($0, original: offer.asset) },
                                       head: { try transfer.accept($0) }, bytes: { try transfer.write($0) })
            try transfer.finish()
            guard try Self.verify(file, identity: offer.identity) else { throw UpdateProblem.invalidDownload }
            return file
        } catch {
            if error is UpdateHTTPError || error as? UpdateProblem == .invalidDownload {
                try? FileManager.default.removeItem(at: metadata)
                try? FileManager.default.removeItem(at: file)
            }
            if error is UpdateHTTPError { throw UpdateProblem.invalidDownload }
            throw error
        }
    }

    static func verify(_ file: URL, identity: UpdateOffer.Identity) throws -> Bool {
        let descriptor = unsafe open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw UpdateProblem.invalidDownload }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size == identity.size else { return false }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            count += Int64(data.count)
            guard count <= identity.size else { return false }
            hash.update(data: data)
        }
        return count == identity.size && UpdateDigest.hex(hash.finalize()) == identity.digest
    }
}

struct PartialUpdate: Codable {
    let identity: UpdateOffer.Identity
    let validator: String?
    let modified: Date
}

private final class UpdateTransfer: Sendable {
    private let received: Mutex<Int64>
    private let offer: UpdateOffer
    private let handle: FileHandle
    private let metadata: URL
    private let clock: UpdateClock
    private let offset: Int64
    private let validator: String?
    private let progress: @Sendable (Int64) throws -> Void

    init(offer: UpdateOffer, handle: FileHandle, metadata: URL, clock: UpdateClock, offset: Int64, validator: String?,
         progress: @escaping @Sendable (Int64) throws -> Void) {
        self.offer = offer
        self.handle = handle
        self.metadata = metadata
        self.clock = clock
        self.offset = offset
        self.validator = validator
        self.progress = progress
        received = Mutex(offset)
    }

    func accept(_ response: HTTPURLResponse) throws {
        guard Self.acceptsEncoding(response) else { throw UpdateProblem.invalidDownload }
        let etag = Self.strongETag(response.value(forHTTPHeaderField: "ETag"))
        switch response.statusCode {
        case 200:
            guard response.expectedContentLength <= offer.identity.size else { throw UpdateProblem.invalidDownload }
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
            received.withLock { $0 = 0 }
        case 206:
            let range = "bytes \(offset)-\(offer.identity.size - 1)/\(offer.identity.size)"
            guard offset > 0, etag != nil, etag == validator, response.value(forHTTPHeaderField: "Content-Range") == range,
                  response.expectedContentLength <= offer.identity.size - offset else { throw UpdateProblem.invalidDownload }
            try handle.seek(toOffset: UInt64(offset))
        case 403, 429:
            throw GitHubUpdateSource.throttle(response, now: clock.wall()) ?? .unavailable
        case 404, 410, 500...599:
            throw UpdateProblem.unavailable
        default:
            throw UpdateProblem.invalidDownload
        }
        try UpdateFiles.write(PartialUpdate(identity: offer.identity, validator: etag, modified: clock.wall()), to: metadata)
    }

    func write(_ data: Data) throws {
        let count = try received.withLock { count in
            guard Int64(data.count) <= offer.identity.size - count else { throw UpdateProblem.invalidDownload }
            do { try handle.write(contentsOf: data) }
            catch { throw UpdateProblem.insufficientSpace }
            count += Int64(data.count)
            return count
        }
        try progress(count)
    }

    func finish() throws {
        guard received.withLock({ $0 }) == offer.identity.size else { throw UpdateProblem.invalidDownload }
        try handle.synchronize()
    }

    private static func strongETag(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 256, value.utf8.count >= 2, value.first == "\"",
              value.last == "\"", value.utf8.dropFirst().dropLast().allSatisfy({ $0 > 32 && $0 != 34 && $0 != 127 })
        else { return nil }
        return value
    }

    private static func acceptsEncoding(_ response: HTTPURLResponse) -> Bool {
        guard let encoding = response.value(forHTTPHeaderField: "Content-Encoding") else { return true }
        return encoding.lowercased() == "identity"
    }
}
