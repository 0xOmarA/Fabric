@testable import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import Testing

/// The background-delivery preference when the registry cannot be read (a busy or damaged `registry.sqlite`): Settings ›
/// Notifications shows the default, on, and says it could not read the setting, and the window's health banner judges
/// the helper's problems as for the default, so they show. Before, an unreadable preference read as off: the pane showed
/// a choice nobody made and the banner hid the helper's problems.
@MainActor
struct BackgroundPreferenceUnreadTests {
    /// The pane: a read preference is shown as read, a newer build's code as off, and an unreadable one as its default
    /// with the "could not read" mark.
    @Test func theSettingsPaneShowsTheDefaultAndSaysItCouldNotRead() {
        // Arrange
        let failure = StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "the registry could not be read"))

        // Act
        let off = NotificationFacts.background(.success(.known(.off)))
        let newer = NotificationFacts.background(.success(.unrecognized(9)))
        let unread = NotificationFacts.background(.failure(failure))

        // Assert
        #expect(off.0 == .off && !off.unread)
        #expect(newer.0 == .off && !newer.unread)
        #expect(unread.0 == .on && unread.unread)
    }

    /// The banner: an unreadable preference is judged as on, a read one as read, a newer build's code as off.
    @Test func theBannerJudgesAnUnreadablePreferenceAsTheDefault() {
        // Arrange
        let knownOff = PreferenceReading.known(.off)
        let unrecognized = PreferenceReading.unrecognized(9)

        // Act
        let unread = AccountHealthBanner.backgroundPreference(nil)
        let off = AccountHealthBanner.backgroundPreference(knownOff)
        let newer = AccountHealthBanner.backgroundPreference(unrecognized)

        // Assert
        #expect(unread == .on)
        #expect(off == .off)
        #expect(newer == .off)
    }
}
