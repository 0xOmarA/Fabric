import FabricCore
import FabricPresentation
import FabricSync

/// The composer model the UI suites build: a composer of the fixture account's main timeline, whose thread messages fall
/// back to their root. Its user is `ComposerModelFixtures.me`, whom no fixture message mentions.
extension ComposerModel {
    /// A main-timeline composer of `room` sending through `sender`, for the fixture account.
    convenience init(room: RoomId, sender: any MessageSending) {
        self.init(room: room, own: ComposerModelFixtures.me, timeline: .main, sender: sender, fallback: RootThreadFallback())
    }
}

/// The account the UI suites' composers write as.
enum ComposerModelFixtures {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
}
