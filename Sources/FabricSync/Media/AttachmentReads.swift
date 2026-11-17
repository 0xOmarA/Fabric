package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricProtocol

/// Reads one attachment's bytes for agent access (AA 7.6, 9; CR-W12-53 (4)): the original through the account's
/// `MediaLocator` with its `RequestSender` (authenticated media from v1.11), and an encrypted attachment decrypted in
/// memory only after its ciphertext hash matched. Nothing is written to a file, so no plaintext of an encrypted room
/// ever reaches disk (ES 1.5.7, attack R2-NOTIFICATIONS-17), and FabricMedia, which the agent cannot link (G3), is not
/// involved.
///
/// A read is bounded to `limit` bytes: the request layer cuts a larger answer one byte past it (`SendOptions.answerLimit`),
/// and either way it is refused as `tooLarge` with at least that size, before any decryption,
/// which keeps one read inside the agent's footprint budget and the 6 MiB outbound line bound (AA 3.7, AA-B4).
///
/// ```swift
/// let reads = AttachmentReads(sender: coordinator, scope: .account(key)) { await facts.mediaEndpointGeneration() }
/// let bytes = try await reads.read(.encrypted(file), trace: .random())
/// ```
package struct AttachmentReads: Sendable {
    /// The largest attachment one read returns: 4 MiB (AA 9).
    package static let limit = 4 << 20

    /// The account's request sender.
    private let sender: any RequestSender
    /// The account's scope.
    private let scope: RequestScope
    /// The endpoint generation the account's locator uses now.
    private let generation: @Sendable () async -> MediaEndpointGeneration

    /// Reads of `scope` through `sender`, with the locator of `generation`.
    package init(sender: any RequestSender, scope: RequestScope, generation: @escaping @Sendable () async -> MediaEndpointGeneration) {
        self.sender = sender
        self.scope = scope
        self.generation = generation
    }

    /// The plaintext bytes of `source`: a plain URI's bytes as served, an encrypted file's decrypted after its hash
    /// matched.
    package func read(_ source: MediaSource, trace: TraceID) async throws(AttachmentReadFailure) -> AttachmentBytes {
        switch source {
        case .plain(let uri):
            let content = try await fetch(uri, trace: trace)
            return AttachmentBytes(bytes: try Self.bytes(of: content.body), contentType: content.contentType)
        case .encrypted(let file):
            let encryption = try Self.encryption(of: file)
            let content = try await fetch(file.url, trace: trace)
            let ciphertext = try Self.bytes(of: content.body)
            return AttachmentBytes(bytes: try Self.decrypt(ciphertext, encryption), contentType: .none)
        }
    }

    /// The response for `uri`, read into memory.
    private func fetch(_ uri: MxcUri, trace: TraceID) async throws(AttachmentReadFailure) -> FabricAPI.MediaContent {
        let locator = MediaLocator(generation: await generation())
        do {
            return try await locator.read(
                uri, through: sender, scope: scope,
                options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace, answerLimit: .atMost(bytes: Self.limit))))
        } catch .protocolViolation(.tooLarge(let cut)) {
            // The request layer cut the answer one byte past the read's own limit: the same refusal as the body check's.
            throw .tooLarge(bytes: Int64(cut) + 1)
        } catch {
            throw .network(error)
        }
    }

    /// The bytes of `body`, refused above `limit` before they are copied.
    private static func bytes(of body: JSONBody) throws(AttachmentReadFailure) -> [UInt8] {
        switch body {
        case .memory(let bytes):
            guard bytes.count <= limit else {
                throw .tooLarge(bytes: Int64(bytes.count))
            }
            return bytes
        case .source(let source):
            guard source.byteCount <= limit else {
                throw .tooLarge(bytes: Int64(source.byteCount))
            }
            do {
                return try source.read(0..<source.byteCount)
            } catch {
                throw .unreadable
            }
        }
    }

    /// The key, IV and hash of `file`, refused when its version or algorithm is not one Fabric opens.
    private static func encryption(of file: EncryptedFile) throws(AttachmentReadFailure) -> AttachmentEncryption {
        guard file.isSupported else {
            throw .unsupported
        }
        do {
            return try AttachmentEncryption(jwkKey: file.key.k, ivBase64: file.iv, sha256Base64: file.hashes.sha256)
        } catch {
            throw .unsupported
        }
    }

    /// `ciphertext` decrypted into memory, returned only when its SHA-256 matched.
    private static func decrypt(_ ciphertext: [UInt8], _ encryption: AttachmentEncryption) throws(AttachmentReadFailure) -> [UInt8] {
        let verdict: AttachmentVerdict<MemoryAttachmentSink>
        do {
            verdict = try AttachmentCipher.decrypt(source: InMemoryBytes(bytes: ciphertext), encryption: encryption, into: MemoryAttachmentSink())
        } catch {
            throw .unreadable
        }
        switch verdict {
        case .hashMatches(let sink): return sink.bytes
        case .hashMismatch: throw .tampered
        }
    }
}

/// An attachment's plaintext as one read returned it.
package struct AttachmentBytes: Sendable, Equatable {
    /// The bytes, at most `AttachmentReads.limit`.
    package let bytes: [UInt8]
    /// The `Content-Type` the server declared for a plain attachment; none for an encrypted one, whose served type
    /// is the ciphertext's and says nothing about the plaintext.
    package let contentType: String?
}

/// Why an attachment could not be read.
package enum AttachmentReadFailure: Error, Sendable {
    /// The download failed.
    case network(NetworkFailure)
    /// The answer is larger than `AttachmentReads.limit`; the size lets the caller name it (`too_large`).
    case tooLarge(bytes: Int64)
    /// The ciphertext's SHA-256 did not match the event's hash (`mediaTampered`).
    case tampered
    /// The encrypted file's version or algorithm is not one Fabric opens.
    case unsupported
    /// The response body or the cipher could not be read.
    case unreadable
}

/// Bytes in memory read by range, for the attachment cipher.
private struct InMemoryBytes: JSONByteSource {
    /// The bytes.
    let bytes: [UInt8]

    /// The number of bytes.
    var byteCount: Int { bytes.count }

    /// Exactly the bytes of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        return Array(bytes[range])
    }
}
