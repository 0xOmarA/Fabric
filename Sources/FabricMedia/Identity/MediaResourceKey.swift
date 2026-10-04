package import FabricAPI
package import FabricCore
package import FabricCrypto
package import FabricProtocol
internal import CryptoKit

/// One fetchable representation of a media object (ES 1.5.2): the identity every view, the fetch machine,
/// both caches and the progress board share.
///
/// A server thumbnail exists only for plain media (the server cannot read ciphertext), so the initialiser
/// refuses `.encrypted` with `.serverThumbnail`.
///
/// ```swift
/// let avatar = try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.crop96, .still))
/// ```
package struct MediaResourceKey: Sendable, Hashable {
    /// Where the bytes come from.
    package let source: MediaSourceRef
    /// Which representation.
    package let variant: MediaVariant

    /// A key; a server thumbnail of an encrypted attachment is refused.
    package init(source: MediaSourceRef, variant: MediaVariant) throws(MediaKeyError) {
        if case .encrypted = source, case .serverThumbnail = variant {
            throw .serverThumbnailOfEncryptedMedia
        }
        self.source = source
        self.variant = variant
    }

    /// The content URI the server serves the bytes from.
    package var uri: MxcUri {
        switch source {
        case .plain(let uri): uri
        case .encrypted(let file): file.uri
        }
    }

    /// The SHA-256 of the key's encoding: the cache file's name and the index's primary key (ES 1.5.3).
    ///
    /// The encoding holds the source kind, the URI and the variant, never key material or the ciphertext hash:
    /// an `mxc` URI names immutable bytes, so the hash adds nothing to the identity of what the server serves
    /// (it is checked whenever the bytes are used), and leaving it out lets a redaction, which knows only the
    /// URIs of the redacted event, compute every cache file of them (`MediaKeyDigest.all(of:)`, MEDIA-09).
    package var digest: MediaKeyDigest {
        MediaKeyDigest(encoding: Self.encoding(source: sourceKind, uri: uri, variant: variant))
    }

    /// The negative-cache and request identity of what the server serves.
    package var serverKey: MediaCacheKey {
        switch variant {
        case .original, .senderThumbnail: MediaCacheKey(uri: uri, variant: .original)
        case .serverThumbnail(let bucket, let animation): MediaCacheKey(uri: uri, variant: .thumbnail(bucket, animation))
        }
    }

    /// Whether the source is plain or encrypted.
    var sourceKind: MediaSourceKind {
        switch source {
        case .plain: .plain
        case .encrypted: .encrypted
        }
    }

    /// The stable text a digest is taken over: source kind, URI and variant.
    static func encoding(source: MediaSourceKind, uri: MxcUri, variant: MediaVariant) -> String {
        let kind: String =
            switch source {
            case .plain: "plain"
            case .encrypted: "encrypted"
            }
        let representation: String =
            switch variant {
            case .original: "original"
            case .senderThumbnail: "sender-thumbnail"
            case .serverThumbnail(let bucket, let animation):
                "thumbnail \(bucket.width)x\(bucket.height) \(bucket.method == .crop ? "crop" : "scale") "
                    + (animation == .still ? "still" : "animated")
            }
        return "fabric-media-key-v1\n\(kind)\n\(uri.rawValue)\n\(representation)"
    }
}

/// Whether a resource's bytes are plain or ciphertext; part of the cache identity, so a plain and an
/// encrypted reference to one URI never share a cache file.
enum MediaSourceKind: CaseIterable {
    /// Plain `mxc` content.
    case plain
    /// An encrypted attachment.
    case encrypted
}

/// The bytes' origin.
package enum MediaSourceRef: Sendable, Hashable {
    /// Plain `mxc` content.
    case plain(MxcUri)
    /// An encrypted attachment (`EncryptedFile` from decrypted content; key material held only in memory).
    case encrypted(EncryptedFileRef)
}

/// The representation fetched.
package enum MediaVariant: Sendable, Hashable {
    /// Original bytes.
    case original
    /// Server thumbnail in a spec bucket (unencrypted media only).
    case serverThumbnail(ThumbnailBucket, ThumbnailAnimation)
    /// The sender's thumbnail (`thumbnail_url` or `thumbnail_file`); the key's source is the thumbnail's own.
    case senderThumbnail
}

/// An encrypted attachment as the media layer holds it: its ciphertext URI and what opens it.
///
/// Built only from a supported `EncryptedFile` (`v2`, `A256CTR`, ES 1.5.6), so an unsupported attachment is
/// a typed failure before any request. Two references are equal when URI, ciphertext hash and key are; the
/// hash ignores the key, so the key never leaves this value through hashing.
package struct EncryptedFileRef: Sendable, Hashable {
    /// The ciphertext's content URI.
    package let uri: MxcUri
    /// Key, IV and ciphertext hash.
    package let encryption: AttachmentEncryption

    /// The reference of a received `EncryptedFile`.
    package init(_ file: EncryptedFile) throws(AttachmentDecryptionFailure) {
        guard file.version == .v2 else {
            throw .unsupportedVersion(file.version.wireValue)
        }
        guard file.key.algorithm == .a256ctr else {
            throw .unsupportedAlgorithm(file.key.algorithm.wireValue)
        }
        do {
            encryption = try AttachmentEncryption(jwkKey: file.key.k, ivBase64: file.iv, sha256Base64: file.hashes.sha256)
        } catch {
            throw AttachmentDecryptionFailure(error)
        }
        uri = file.url
    }

    /// The reference of a file Fabric staged itself (its own uploads, ES 1.5.7).
    package init(uri: MxcUri, encryption: AttachmentEncryption) {
        self.uri = uri
        self.encryption = encryption
    }

    /// URI, hash and key (compared in constant time) all equal.
    package static func == (lhs: EncryptedFileRef, rhs: EncryptedFileRef) -> Bool {
        lhs.uri == rhs.uri && lhs.encryption == rhs.encryption
    }

    /// Hashes the URI and the ciphertext hash, never the key.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(uri)
        hasher.combine(encryption.ciphertextSHA256)
    }
}

/// The SHA-256 of a `MediaResourceKey`'s encoding.
package struct MediaKeyDigest: Sendable, Hashable {
    /// The 32 digest bytes.
    package let bytes: [UInt8]

    /// The digest of the stored bytes of an index row.
    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The digest of a key encoding.
    init(encoding: String) {
        bytes = Array(SHA256.hash(data: Array(encoding.utf8)))
    }

    /// Every digest a resource of `uri` can have: both source kinds, every variant. A redaction evicts these
    /// (MEDIA-09), since it knows the URIs of the redacted event but not which representations were fetched.
    package static func all(of uri: MxcUri) -> [MediaKeyDigest] {
        let thumbnails = ThumbnailBucket.allCases.flatMap { bucket in
            [MediaVariant.serverThumbnail(bucket, .still), .serverThumbnail(bucket, .animatedIfAvailable)]
        }
        let variants = [MediaVariant.original, .senderThumbnail] + thumbnails
        return MediaSourceKind.allCases.flatMap { kind in
            variants.map { MediaKeyDigest(encoding: MediaResourceKey.encoding(source: kind, uri: uri, variant: $0)) }
        }
    }

    /// Lower-case hexadecimal: the cache file's name.
    package var hex: String {
        bytes.map { byte in
            let digits = Array("0123456789abcdef")
            return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
        }.joined()
    }
}

/// Why a media key could not be built.
package enum MediaKeyError: Error, Sendable, Equatable {
    /// The server cannot thumbnail ciphertext.
    case serverThumbnailOfEncryptedMedia
}
