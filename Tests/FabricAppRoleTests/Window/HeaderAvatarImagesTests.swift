import AppKit
import CoreImage
@testable import FabricAppRole
import FabricCore
import FabricMedia
import FabricUI
import Testing

/// The conversation header's pictures across a change of avatar source (DESIGN.md 3.7.1 item 2, 3.7.2): tokens are
/// numbered per source, so a token of one source must never be released to another.
@MainActor
struct HeaderAvatarImagesTests {
    /// A released callback cannot replace the current account's cached or newly decoded photo of the same URI.
    @Test func switchingSourcesIgnoresAReleasedPhotoDelivery() throws {
        // Arrange
        let uri = try MxcUri("mxc://example.org/tern")
        let rect = CGRect(x: 0, y: 0, width: 12, height: 12)
        let context = CIContext()
        let stale = try #require(context.createCGImage(CIImage(color: .red).cropped(to: rect), from: rect))
        let kept = try #require(context.createCGImage(CIImage(color: .blue).cropped(to: rect), from: rect))
        let fresh = try #require(context.createCGImage(CIImage(color: .green).cropped(to: rect), from: rect))
        let header = HeaderAvatarImages()
        let first = CountingAvatars()
        let second = CountingAvatars()
        second.kept[uri] = kept
        header.want([uri], from: first)

        // Act
        header.want([uri], from: second)
        let immediate = header.images[uri]
        first.deliver(stale, to: MediaInterestToken(value: 1))
        let afterStale = header.images[uri]
        second.deliver(fresh, to: MediaInterestToken(value: 1))

        // Assert
        #expect(first.released == [MediaInterestToken(value: 1)])
        #expect(second.asked == [uri])
        #expect(immediate == kept)
        #expect(afterStale == kept)
        #expect(header.images[uri] == fresh)
    }

    /// After the first source went away (its account's session freed), the header's pictures come from the new source:
    /// nothing of the old source is released to the new one, whose own subscriptions (a list row's, token 1) stay, and
    /// every picture still wanted is subscribed from the new source.
    @Test func aNewSourceAfterTheOldWentAwayReleasesNothingOfTheOld() throws {
        // Arrange
        let alice = try MxcUri("mxc://fabric.test/alice")
        let bob = try MxcUri("mxc://fabric.test/bob")
        let images = HeaderAvatarImages()
        var first: CountingAvatars? = CountingAvatars()
        images.want([alice, bob], from: try #require(first))
        let second = CountingAvatars()
        let listRow = second.subscribe(try MxcUri("mxc://fabric.test/row"), pixels: 32) { _ in }

        // Act
        first = nil
        images.want([alice], from: second)

        // Assert
        #expect(listRow == MediaInterestToken(value: 1))
        #expect(second.released.isEmpty)
        #expect(second.asked == [try MxcUri("mxc://fabric.test/row"), alice])
    }
}

/// Avatar images that number their tokens from 1, as `RepositoryRoomAvatars` does, and record what was asked for and
/// released.
@MainActor
final class CountingAvatars: RoomAvatarImages {
    /// The URIs asked for, in order.
    private(set) var asked: [MxcUri] = []
    /// The tokens released, in order.
    private(set) var released: [MediaInterestToken] = []
    /// The number of the last token.
    private var last: UInt64 = 0
    /// The cache exposed by this test source.
    var kept: [MxcUri: CGImage] = [:]
    /// Deliveries held until the test acts, even when a token has just been released.
    private var deliveries: [MediaInterestToken: (CGImage) -> Void] = [:]

    /// Records the request and numbers its token.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        last += 1
        asked.append(uri)
        let token = MediaInterestToken(value: last)
        deliveries[token] = deliver
        return token
    }

    /// Records the release.
    func release(_ token: MediaInterestToken) {
        released.append(token)
    }

    /// The picture available before its subscription delivers.
    func keptPhoto(_ uri: MxcUri) -> CGImage? {
        kept[uri]
    }

    /// Delivers a held image for a known token.
    func deliver(_ image: CGImage, to token: MediaInterestToken) {
        deliveries[token]?(image)
    }
}
