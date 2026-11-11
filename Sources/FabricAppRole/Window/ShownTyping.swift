package import FabricCore
package import FabricPresentation
package import FabricUI
internal import AppKit
internal import FabricStore

/// The typing line of the conversation the window shows (DESIGN C59, `typing_notifications.md` 3 to 21): who else is
/// typing in the shown room, as the room's `TypingModel` reads the account's `m.typing` list (`AccountEphemeral`),
/// written into the strip of the conversation card's composer (`ComposerSurfaceView.showTyping`), never the thread
/// card's, since `m.typing` names no thread.
///
/// The account's session makes one for each room it shows and ends it when it shows another or none. The line follows
/// every change of the model while `shows` holds (the session draws in the window and the pane still shows the room's
/// composer), so a session the window no longer shows never writes over another account's line; it goes when the list
/// empties, which the model does when sync stops or the account leaves the room, and when the follower ends.
///
/// ```swift
/// typing?.end()
/// typing = ShownTyping(room: room, surface: surface, strip: pane.composerSurface) { pane.composer === composer }
/// ```
package final class ShownTyping {
    /// The room whose typing it shows.
    package let room: RoomId
    /// Who is typing there.
    private let model: TypingModel
    /// The strip the line is drawn in.
    private weak var strip: ComposerSurfaceView?
    /// Whether the strip still belongs to the room.
    private let shows: @MainActor () -> Bool
    /// The re-reads after a change, counted in the account feed's census (backbone 6.4).
    private let tasks: ModelTasks
    /// Whether the follower ended.
    private var ended = false
    /// Announces the line to VoiceOver within its cap (DESIGN.md 3.32.6), if the window announces.
    private let announcer: TypingAnnouncer?

    /// A follower of `room`'s typing list in `surface`'s account, drawing it in `strip` and handing it to `announcer`
    /// while `shows` holds.
    package init(
        room: RoomId, surface: AccountSurface, strip: ComposerSurfaceView, announcer: TypingAnnouncer? = nil, shows: @escaping @MainActor () -> Bool
    ) {
        self.room = room
        self.strip = strip
        self.shows = shows
        self.announcer = announcer
        announcer?.reset()
        tasks = ModelTasks(census: surface.feed.census)
        model = TypingModel(source: surface.ephemeral, room: room, account: surface.account.userId, readers: surface.readers, feed: surface.feed)
        follow()
    }

    /// The people the line names now (tests and diagnostics).
    package var typing: [TypingMember] {
        model.typing
    }

    /// Draws the list as it is now and re-reads it at its next change.
    private func follow() {
        guard !ended else {
            return
        }
        let members = withObservationTracking {
            model.typing
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.follow()
                }
            }
        }
        guard shows() else {
            return
        }
        strip?.showTyping(TypingLine.attributedText(of: members))
        if let strip {
            announcer?.typingChanged(TypingLine.text(of: members), from: strip)
        }
    }

    /// The window shows another room, none, or another account: the line goes (while the strip is still the room's) and
    /// nothing is drawn any more.
    package func end() {
        guard !ended else {
            return
        }
        ended = true
        tasks.cancelAll()
        if shows() {
            strip?.showTyping(nil)
        }
    }
}
