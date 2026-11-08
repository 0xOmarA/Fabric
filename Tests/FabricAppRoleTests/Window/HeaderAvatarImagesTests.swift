import AppKit
@testable import FabricAppRole
import FabricCore
import FabricMedia
import FabricUI
import Testing

/// The conversation header's pictures across a change of avatar source (DESIGN.md 3.7.1 item 2, 3.7.2): tokens are
/// numbered per source, so a token of one source must never be released to another.
@MainActor
struct HeaderAvatarImagesTests {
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

    /// Records the request and numbers its token.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        last += 1
        asked.append(uri)
        return MediaInterestToken(value: last)
    }

    /// Records the release.
    func release(_ token: MediaInterestToken) {
        released.append(token)
    }
}
