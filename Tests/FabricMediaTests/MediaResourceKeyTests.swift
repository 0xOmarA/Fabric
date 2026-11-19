import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import Foundation
import Testing

/// Media resource identity and cache names (ES 1.5.2, 1.5.3).
struct MediaResourceKeyTests {
    /// The server cannot thumbnail ciphertext, so a server thumbnail of an encrypted attachment is refused.
    @Test func serverThumbnailOfEncryptedAttachmentIsRefused() throws {
        // Arrange
        let fixture = try encryptAttachment(Data("x".utf8))
        let source = MediaSourceRef.encrypted(EncryptedFileRef(uri: try RepositoryHarness.uri("enc"), encryption: fixture.encryption))

        // Act
        let result = Result { () throws(MediaKeyError) in try MediaResourceKey(source: source, variant: .serverThumbnail(.crop96, .still)) }

        // Assert
        #expect(throws: MediaKeyError.serverThumbnailOfEncryptedMedia) { try result.get() }
    }

    /// The cache name depends on source kind, URI and variant only: two encryptions of one URI share it, a
    /// plain reference and another variant do not, and the name is 64 hexadecimal digits.
    @Test func digestNamesWhatServerServesWithoutKeyMaterial() throws {
        // Arrange
        let uri = try RepositoryHarness.uri("named")
        let first = try encryptAttachment(Data("one".utf8))
        let second = try encryptAttachment(Data("two".utf8))
        let encryptedA = try MediaResourceKey(source: .encrypted(EncryptedFileRef(uri: uri, encryption: first.encryption)), variant: .original)
        let encryptedB = try MediaResourceKey(source: .encrypted(EncryptedFileRef(uri: uri, encryption: second.encryption)), variant: .original)
        let plain = try MediaResourceKey(source: .plain(uri), variant: .original)
        let thumbnail = try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.crop32, .still))

        // Act
        let digests = [encryptedA, encryptedB, plain, thumbnail].map(\.digest)

        // Assert
        #expect(digests[0] == digests[1])
        #expect(Set(digests).count == 3)
        #expect(digests.allSatisfy { $0.hex.count == 64 && $0.hex.allSatisfy(\.isHexDigit) })
        #expect(encryptedA != encryptedB)
    }

    /// Every digest a resource of a URI can have is among the digests a redaction of that URI evicts, and
    /// none of another URI is.
    @Test func evictionDigestsCoverEveryRepresentationOfURI() throws {
        // Arrange
        let uri = try RepositoryHarness.uri("everything")
        let fixture = try encryptAttachment(Data("e".utf8))
        let keys = try [
            MediaResourceKey(source: .plain(uri), variant: .original),
            MediaResourceKey(source: .plain(uri), variant: .senderThumbnail),
            MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.scale800x600, .animatedIfAvailable)),
            MediaResourceKey(source: .encrypted(EncryptedFileRef(uri: uri, encryption: fixture.encryption)), variant: .senderThumbnail),
        ]
        let other = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("other")), variant: .original)

        // Act
        let evicted = Set(MediaKeyDigest.all(of: uri))

        // Assert
        #expect(keys.allSatisfy { evicted.contains($0.digest) })
        #expect(!evicted.contains(other.digest))
        #expect(evicted.count == 24)
    }

    /// The names a process without the media cache removes for a deleted message's URI (`MediaCacheFiles`, the
    /// background part's removal) are exactly the cache's own file names of that URI. Fails if either side changes the
    /// key's encoding, a variant or a bucket without the other: a deleted picture's file would stay.
    @Test func theNamesRemovedWithoutTheCacheAreTheCachesOwn() throws {
        // Arrange
        let uri = try RepositoryHarness.uri("deleted")

        // Act
        let names = MediaCacheFiles.names(of: uri)

        // Assert
        #expect(Set(names) == Set(MediaKeyDigest.all(of: uri).map(\.hex)))
        #expect(names.count == 24)
    }
}
