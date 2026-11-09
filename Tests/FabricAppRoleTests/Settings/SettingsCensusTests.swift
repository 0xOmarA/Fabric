import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import FabricTestTime
import Testing

/// The account settings' models built over the account's feed count their tasks in the feed's census (backbone 6.4,
/// CR-W13-70): the own profile and "Show when I'm online" take `ModelTasks(census: feed.census)`, so over the surface's
/// feed their followers count in `AppSystem.census` beside the session's and the settings' own tasks.
///
/// Each model is built from the parts of a launched window, as `AccountSettings` builds it, but over a feed of its own
/// counted in a census of its own, so the census holds the model's tasks alone and the count read right after the follower
/// started is exact whatever the app's other models start or end meanwhile. The app runs on a scene clock nothing
/// advances.
@MainActor
@Suite(.scratchDirectory)
struct SettingsCensusTests {
    /// Starting to follow the own profile counts one task in its feed's census: the first reading, which starts the
    /// reads' follower of the account's own member events. A profile whose root counted elsewhere would leave the
    /// census at zero.
    @Test func ownProfileCountsItsMemberFollowerInItsFeedCensus() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
        let process = try #require(open.composition.process)
        let surface = open.session.surface
        let census = ResourceCensus.standalone()
        let tasks = census.counter(CensusName("tasks.modelTasks"))
        let profile = ProfileSettings.composed(
            owner: surface.owner, readers: surface.readers, feed: ChangeFeed(census: census), sender: process.environment.network.sender,
            account: surface.key, access: .member, user: surface.account.userId, homeserver: surface.account.homeserver,
            staging: process.environment.paths.account(surface.key).stagingFolder, zone: { TimeZone.gmt }, opener: RecordedPages())

        // Act
        profile.startFollowing()
        let following = tasks.current
        await open.close()

        // Assert
        #expect(following == 1)
        withExtendedLifetime(profile) {}
    }

    /// Starting to follow "Show when I'm online" counts one task in its feed's census: the follower that reads the stored
    /// choice at every commit. A setting whose root counted elsewhere would leave the census at zero.
    @Test func presenceSettingCountsItsFollowerInItsFeedCensus() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
        let surface = open.session.surface
        let census = ResourceCensus.standalone()
        let tasks = census.counter(CensusName("tasks.modelTasks"))
        let presence = PresenceSetting(readers: surface.readers, feed: ChangeFeed(census: census), commands: surface.commands)

        // Act
        presence.startFollowing()
        let following = tasks.current
        await open.close()

        // Assert
        #expect(following == 1)
        withExtendedLifetime(presence) {}
    }
}
