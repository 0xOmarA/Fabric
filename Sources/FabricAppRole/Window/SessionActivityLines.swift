package import FabricCore
package import FabricPresentation
package import FabricStore
package import FabricSync
internal import os

/// Which activity lines each conversation of one account leaves out (DESIGN 3.8.8.3, 3.8.8.7): Settings' choices and
/// every conversation's overrides, read from the account's store (pending edits included, so a choice shows at once,
/// offline too) before the window shows a conversation, and read again at every change of the account's data, so a
/// choice made here, in the sheet or on another Mac reaches the open conversation without reopening it.
///
/// The window asks `visibility(of:)` when it opens a conversation, so it opens with its lines already left out, and
/// `changed` tells it when a read changed what a conversation leaves out (`TimelineModel.showActivity(_:)` reads the
/// window again around the row the person reads).
///
/// ```swift
/// let first = await SessionActivityLines.firstRead(surface.readers)      // before the session is made
/// let lines = SessionActivityLines(readers: surface.readers, feed: surface.feed, tasks: tasks, first: first)
/// let model = TimelineModel(..., visibility: lines.visibility(of: room))
/// ```
@MainActor
package final class SessionActivityLines {
    /// Settings' choices as last read.
    private var settings = ActivityLineSettings.standard
    /// The conversations with overrides as last read.
    private var conversations: [RoomId: ConversationActivityLines] = [:]
    /// The account's store.
    private let readers: ReaderPool
    /// The account's change feed.
    private let feed: ChangeFeed
    /// The reads after the first.
    private let tasks: ModelTasks
    /// Whether the account's data is followed.
    private var following = false
    /// The number of the latest read, so an earlier read that ends later is dropped.
    private var reads = 0
    /// Called after a read that changed what some conversation leaves out.
    package var changed: () -> Void = {}

    /// The choices of the account whose store `readers` read and whose commits `feed` carries, starting from `first`.
    package init(readers: ReaderPool, feed: ChangeFeed, tasks: ModelTasks, first: ActivityLinesRead? = nil) {
        self.readers = readers
        self.feed = feed
        self.tasks = tasks
        if let first {
            settings = first.settings
            conversations = first.conversations
        }
    }

    /// The account's choices as its store holds them now, read before the session is made so the first conversation
    /// opens with its lines already left out; nil when the store cannot be read (every line shows until a later read).
    package static func firstRead(_ readers: ReaderPool) async -> ActivityLinesRead? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                ActivityLinesRead(
                    settings: try ActivityLineChoices.settings(in: snapshot), conversations: try ActivityLineChoices.everyConversation(in: snapshot))
            }.value
        } catch {
            Log.ui.error("the activity line choices could not be read: \(cases: error)")
            return nil
        }
    }

    /// Whether Settings hide `kind` now, whatever a conversation chose.
    package func settingsHide(_ kind: ActivityLineKind) -> Bool {
        settings.hidden.contains(kind)
    }

    /// What `room` leaves out now.
    package func visibility(of room: RoomId) -> ActivityLineVisibility {
        ActivityLineVisibility(settings: settings, conversation: conversations[room] ?? .sameAsSettings)
    }

    /// Follows every change of the account's data, reading the choices once now; calling it again changes nothing.
    package func follow() {
        guard !following else {
            return
        }
        following = true
        let subscription = feed.subscribe([.accountData])
        tasks.spawn { [weak self] in
            await self?.read()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.read()
            }
        }
    }

    /// Reads Settings' choices and every conversation's overrides; a change of either tells `changed`.
    private func read() async {
        reads += 1
        let number = reads
        let read: (ActivityLineSettings, [RoomId: ConversationActivityLines])
        do {
            read = try await readers.read { snapshot throws(StoreFailure) in
                (try ActivityLineChoices.settings(in: snapshot), try ActivityLineChoices.everyConversation(in: snapshot))
            }.value
        } catch {
            Log.ui.error("the activity line choices could not be read: \(cases: error)")
            return
        }
        guard number == reads, read.0 != settings || read.1 != conversations else {
            return
        }
        settings = read.0
        conversations = read.1
        changed()
    }
}

/// One read of an account's activity line choices.
nonisolated package struct ActivityLinesRead: Sendable {
    /// Settings' choices.
    package let settings: ActivityLineSettings
    /// The conversations with overrides.
    package let conversations: [RoomId: ConversationActivityLines]
}
