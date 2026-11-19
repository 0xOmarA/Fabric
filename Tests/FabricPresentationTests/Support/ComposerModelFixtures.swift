import FabricCore
import FabricPresentation
import FabricSync

/// The composer models the presentation suites build: a composer of the timeline `mode` writes in (a thread's for a
/// thread mode or a reply within a thread, the main timeline's otherwise), started in `mode`, for the fixture account
/// `ComposerModelFixtures.me`, whose thread messages fall back to their root.
extension ComposerModel {
    /// A composer of `room` in `mode`, sending through `sender`, for an account of `capabilities`.
    convenience init(room: RoomId, mode: ComposerMode = .new, sender: any MessageSending, capabilities: LiveCapabilities = LiveCapabilities(.member)) {
        let timeline: ThreadSelection =
            switch mode {
            case .thread(let root), .reply(_, .thread(let root)): .thread(root: root)
            case .new, .reply(_, .main), .edit: .main
            }
        self.init(room: room, own: ComposerModelFixtures.me, timeline: timeline, sender: sender, fallback: RootThreadFallback(), capabilities: capabilities)
        setMode(mode)
    }
}

/// The account the presentation suites' composers write as.
enum ComposerModelFixtures {
    /// The account's user, whom no fixture message mentions.
    static let me = try! UserId("@me:example.org")
}
