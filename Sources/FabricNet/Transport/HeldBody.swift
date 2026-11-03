import FabricAPI
import Foundation

/// The body bytes a `ResponseCollector` holds in memory until the body finishes or spills (backbone 2.1).
///
/// A large `/sync` body used to arrive in one `[UInt8]` that grew by doubling up to the 4 MiB threshold and was then
/// copied into a `Data` before the spill write, so receiving a 20 MiB catch-up held about 12 MiB at once and left
/// those large blocks cached by the allocator (BB-A22). Here a body whose length the head declares is kept in one
/// buffer reserved at exactly that length, which never grows, and any other body is kept as the chunks URLSession
/// delivered, which needs no large contiguous block while it arrives and is written to the spill file chunk by
/// chunk without a copy. Only a body that finishes in memory is joined, once, into the `[UInt8]` of
/// `JSONBody.memory`.
enum HeldBody {
    /// A buffer reserved at the declared length; its bytes so far.
    case reserved([UInt8])
    /// The delivered chunks in order, and how many bytes they hold together.
    case chunks([Data], byteCount: Int)

    /// Nothing held yet, in the form the declared length allows: reserved when the head declares the exact length
    /// of a body of at most `limit` bytes, chunked otherwise (no length, a content-encoded length that URLSession
    /// decodes into a different size, or a length too large to reserve before any byte arrived).
    init(declared: DeclaredLength, limit: Int) {
        switch declared {
        case .exact(let length) where length <= limit:
            var bytes: [UInt8] = []
            bytes.reserveCapacity(length)
            self = .reserved(bytes)
        case .exact, .encoded, .unknown:
            self = .chunks([], byteCount: 0)
        }
    }

    /// Nothing held, before the head arrived and after the bytes moved on.
    static let empty = HeldBody.chunks([], byteCount: 0)

    /// The bytes held.
    var byteCount: Int {
        switch self {
        case .reserved(let bytes): bytes.count
        case .chunks(_, let byteCount): byteCount
        }
    }

    /// The size of each separate buffer holding the bytes: the one reserved buffer, or every delivered chunk.
    var bufferSizes: [Int] {
        switch self {
        case .reserved(let bytes): bytes.isEmpty ? [] : [bytes.count]
        case .chunks(let chunks, _): chunks.map(\.count)
        }
    }

    /// Appends `data`. The payload is taken out of `self` before it changes, so it is the only reference and grows
    /// in place rather than being copied; the count saturates rather than trapping.
    mutating func append(_ data: Data) {
        switch self {
        case .reserved(var bytes):
            self = .empty
            bytes.append(contentsOf: data)
            self = .reserved(bytes)
        case .chunks(var chunks, let byteCount):
            self = .empty
            chunks.append(data)
            let sum = byteCount.addingReportingOverflow(data.count)
            self = .chunks(chunks, byteCount: sum.overflow ? Int.max : sum.partialValue)
        }
    }

    /// The held bytes as one buffer, for a body that finishes in memory.
    consuming func joined() -> [UInt8] {
        switch consume self {
        case .reserved(let bytes):
            return bytes
        case .chunks(let chunks, let byteCount):
            var bytes: [UInt8] = []
            bytes.reserveCapacity(byteCount)
            for chunk in chunks {
                bytes.append(contentsOf: chunk)
            }
            return bytes
        }
    }

    /// Writes the held bytes to `handle` in order, without copying them into one buffer first.
    consuming func write(to handle: FileHandle) throws {
        switch consume self {
        case .reserved(let bytes):
            try handle.write(contentsOf: bytes)
        case .chunks(let chunks, _):
            for chunk in chunks {
                try handle.write(contentsOf: chunk)
            }
        }
    }
}

/// What a response head says about the size of the body URLSession will deliver.
enum DeclaredLength: Equatable {
    /// No usable `Content-Length` (a streamed or HTTP/2 response without one, or a malformed value).
    case unknown
    /// `Content-Length` of an unencoded body: exactly the bytes that will be delivered.
    case exact(Int)
    /// `Content-Length` of a content-encoded body, which URLSession decodes: the delivered size differs, and is
    /// at least about this large (compression only grows incompressible data by a few header bytes).
    case encoded(Int)

    /// The length `head` declares.
    init(head: ResponseHead) {
        guard
            let text = head.headers.value(of: "Content-Length"),
            let length = Int(text.trimmingCharacters(in: .whitespaces)), length >= 0
        else {
            self = .unknown
            return
        }
        switch head.headers.value(of: "Content-Encoding")?.trimmingCharacters(in: .whitespaces).lowercased() {
        case .none, .some(""), .some("identity"): self = .exact(length)
        case .some: self = .encoded(length)
        }
    }

    /// Whether the body is known to be larger than `threshold` before its first byte, so it can go to its spill
    /// file from the start and never be held in memory.
    func exceeds(_ threshold: Int) -> Bool {
        switch self {
        case .exact(let length), .encoded(let length): length > threshold
        case .unknown: false
        }
    }
}
