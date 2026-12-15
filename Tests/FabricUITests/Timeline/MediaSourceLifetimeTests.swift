import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricRichText
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricTextLayout
import FabricUI
import Foundation
import Synchronization
import Testing

@testable import FabricPresentation

/// Who keeps the timeline's media sources and their reads alive (C77, C78, BB 6.4; CR-W13-170): a source's reading task
/// holds the source only while it records its subscription, so a source whose owners let go is freed, its read ends
/// and the subscription goes back to the repository; and the timeline's interest trackers give back what they hold
/// when they go with their window, so no interest outlives the window it served.
///
/// Each source is built inside a task of a tracked activity, as the composition builds it, so its reading tasks are
/// counted there and `quiescent()` returns once every one of them reached its next wait or ended.
@MainActor
@Suite(.scratchDirectory)
struct MediaSourceLifetimeTests {
    /// The room of the window test.
    static let room = try! RoomId("!pictures:example.org")
    /// The image the sources are asked for.
    static let picture = try! MxcUri("mxc://example.org/picture")

    /// A timeline image source whose owners let go is freed although a row's read is under way: the read ends and its
    /// subscription goes back to the repository.
    @Test func timelineImageSourceWhoseOwnersLetGoEndsItsReadAndGivesItsSubscriptionBack() async throws {
        // Arrange
        let activity = Activity.tracked()
        let files = try CountingMediaFiles.overRepository(named: "image-source")
        var source = await MediaSourceBuilding.built(in: activity) { RepositoryMediaInterest(repository: files, scale: 2) }
        _ = source?.subscribe(try Self.photo(), priority: .visible) { _ in }
        await activity.quiescent()
        let whileHeld = SourceReading(activity: activity, files: files)
        let reference = HeldWeakly(source)

        // Act
        source = nil
        await activity.quiescent()

        // Assert
        #expect(whileHeld.live == 1)
        #expect(whileHeld.subscribed.count == 1)
        #expect(reference.isFreed, "the source's read kept the source alive")
        #expect(activity.snapshot?.live == 0)
        #expect(files.released == whileHeld.subscribed)
    }

    /// An inline image source whose owners let go is freed although a text's read is under way: the read ends and its
    /// subscription goes back to the repository.
    @Test func inlineImageSourceWhoseOwnersLetGoEndsItsReadAndGivesItsSubscriptionBack() async throws {
        // Arrange
        let activity = Activity.tracked()
        let files = try CountingMediaFiles.overRepository(named: "inline-source")
        var source = await MediaSourceBuilding.built(in: activity) { RepositoryInlineImages(repository: files) }
        _ = source?.subscribe(Self.emote, pixels: 36) { _ in }
        await activity.quiescent()
        let whileHeld = SourceReading(activity: activity, files: files)
        let reference = HeldWeakly(source)

        // Act
        source = nil
        await activity.quiescent()

        // Assert
        #expect(whileHeld.live == 1)
        #expect(whileHeld.subscribed.count == 1)
        #expect(reference.isFreed, "the source's read kept the source alive")
        #expect(activity.snapshot?.live == 0)
        #expect(files.released == whileHeld.subscribed)
    }

    /// A timeline showing image rows that goes with its window, nothing having hidden it, gives every image interest
    /// back to its source.
    @Test func timelineFreedWithItsWindowGivesBackItsImageInterest() async throws {
        // Arrange
        let store = try await ListsStore.make(named: "window-images")
        try await store.join(Self.room, name: "Pictures", members: [ListsStore.alice])
        try await store.sync((0..<3).map(Self.photoMessage))
        let media = TimelineMediaInterestTests.RecordingMedia()

        // Act
        let shown = await Self.showImagesAndLetGo(store, media: media)
        await store.release()

        // Assert
        #expect(shown.heldWhileShown > 0)
        #expect(shown.controller.isFreed)
        #expect(media.held.isEmpty)
    }

    /// The timeline's inline images, let go while texts still hold interest, give every interest back to their source.
    @Test func inlineImagesLetGoGiveBackEveryInterest() throws {
        // Arrange
        let source = RecordingInlineImages(delivering: nil)
        var inline: TimelineInlineImages? = TimelineInlineImages(source: source, scale: 2)
        _ = inline?.subscribe(Self.emote, points: 18) { _ in }
        _ = inline?.subscribe(Self.emote, points: 36) { _ in }
        let heldWhileKept = source.held

        // Act
        inline = nil

        // Assert
        #expect(heldWhileKept == 2)
        #expect(source.held == 0)
    }

    /// The custom emote the inline image tests ask for.
    static let emote = InlineImage(source: picture, alt: UserText("a waving cat"), kind: .customEmote(title: UserText("cat_wave")))

    /// An image row's media: a plain picture with no declared size.
    static func photo(authorship: FabricPresentation.Authorship = .others, edit: EditMark = .unedited) throws -> MediaItem {
        let header = EventHeader(
            event: try EventId("$picture:example.org"), sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")),
            authorship: authorship, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: edit, reactions: [],
            thread: .none, authenticity: .notEncrypted)
        return MediaItem(
            header: header, kind: .image, media: MediaMessage(url: picture), body: UserText("picture.png"), caption: nil, reply: .none,
            mentionsOfYou: .unmentioned)
    }

    @Test func placedPhotoBridgesToTheRealDownloadButNeverOverAnEdit() throws {
        // Arrange
        let source = TimelineMediaInterestTests.KeepingMedia()
        let interest = TimelineMediaInterest(source: source)
        let preview = try TimelineMediaInterestTests.picture()
        let transaction = try TransactionId("photo")
        let row = TimelineRowID.item(.outgoing(transaction))
        let photo = try Self.photo(authorship: .own)
        let placed = TimelineItem(id: row, content: .media(photo))
        let edited = TimelineItem(id: row, content: .media(try Self.photo(authorship: .own, edit: .edited)))
        let other = TimelineItem(id: row, content: .media(try Self.photo()))
        let frame = NSRect(x: 0, y: 0, width: 600, height: 200)

        // Act
        source.uploadPictures?.keepUpload(preview, for: transaction)
        let pending = interest.shownTile(for: placed)
        let replacement = interest.shownTile(for: edited)
        let unrelated = interest.shownTile(for: other)
        interest.viewportChanged(frames: [RowFrame(item: placed, rect: frame)], viewport: frame)
        let deliver = try #require(source.deliveries[.item(.event(photo.header.event))])
        deliver(.failed(.connection))
        let failure = interest.shownTile(for: placed)
        deliver(.picture(preview))

        // Assert
        #expect(pending == .preview(preview))
        #expect(replacement == .placeholder)
        #expect(unrelated == .placeholder)
        #expect(failure == .failed(.connection))
        #expect(interest.shownTile(for: placed) == .picture(preview))
        #expect(source.uploadPictures?.uploadPreview(for: transaction) == nil)
    }

    /// Alice's photo message numbered `index`.
    static func photoMessage(_ index: Int) -> ListsMessage {
        ListsMessage(
            "$picture\(index)", in: room, from: ListsStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"picture \#(index)","url":"mxc://example.org/p\#(index)","info":{"w":800,"h":600}}"#,
            at: 1_700_000_100_000 + Int64(index))
    }

    /// Shows the room in a window of its own whose timeline registers image interest with `media`, reads what the test
    /// checks, and lets the window go without hiding the timeline: the controller is referenced only weakly past the
    /// return.
    private static func showImagesAndLetGo(_ store: ListsStore, media: TimelineMediaInterestTests.RecordingMedia) async -> ShownImages {
        let window = TimelineWindow(store: store, media: TimelineMediaInterest(source: media))
        _ = await window.show(room)
        return ShownImages(heldWhileShown: media.held.count, controller: HeldWeakly(window.timeline))
    }
}

/// What a window showing image rows held, and a weak reference to its timeline controller once the window was let go.
@MainActor
private struct ShownImages {
    /// The image interests the source held while the window showed the rows.
    let heldWhileShown: Int
    /// The window's timeline controller.
    let controller: HeldWeakly<TimelineViewController>
}

/// What a source's reads held at one moment: the activity's live tasks and the subscriptions the repository gave out.
@MainActor
struct SourceReading {
    /// The tracked tasks alive.
    let live: Int?
    /// The subscriptions given out, in order.
    let subscribed: [SubscriptionID]

    /// The reading of `activity` and `files` now.
    init(activity: Activity, files: CountingMediaFiles) {
        live = activity.snapshot?.live
        subscribed = files.subscribed
    }
}

/// A weak reference, so a test reads whether an object outlived everything the test let go of.
@MainActor
struct HeldWeakly<Object: AnyObject> {
    /// The object while something else holds it.
    weak var object: Object?

    /// Whether the object is gone: a Boolean, so a failed check names the leak without describing the object.
    var isFreed: Bool {
        object == nil
    }

    /// A weak reference to `object` (none to nothing).
    init(_ object: Object?) {
        self.object = object
    }
}

/// Builds media sources the way the composition does: inside a task of a tracked activity, so the source's task root
/// (`ModelTasks`, which takes the activity of the task that built it) counts its reads there.
@MainActor
enum MediaSourceBuilding {
    /// The source `make` builds inside a task of `activity`; the caller holds the only reference.
    static func built<Source: AnyObject>(in activity: Activity, _ make: @escaping @MainActor () -> Source) async -> Source? {
        let slot = BuiltSlot<Source>()
        await activity.root("test.buildSource") { @MainActor in slot.source = make() }.value
        return slot.take()
    }
}

/// Hands a source built inside a task back to the test, keeping no reference once taken.
@MainActor
private final class BuiltSlot<Source: AnyObject> {
    /// The source until it is taken.
    var source: Source?

    /// An empty slot.
    init() {}

    /// The source; the slot forgets it.
    func take() -> Source? {
        defer { source = nil }
        return source
    }
}

/// The account's media repository as the sources see it, counting the subscriptions it gives out and gets back: a real
/// repository over a scratch folder whose loop never runs, so a subscription stays queued and its read waits.
final class CountingMediaFiles: FabricUI.MediaFiles {
    /// The repository.
    private let repository: MediaRepository
    /// The subscriptions given out and released, in order.
    private let counts = Mutex(MediaFileCounts())

    /// Counts over `repository`.
    init(repository: MediaRepository) {
        self.repository = repository
    }

    /// Counts over a repository in a scratch folder named `name`, on a manual clock nobody moves.
    static func overRepository(named name: String) throws -> CountingMediaFiles {
        let root = try TestScratch.newFolder(named: name)
        let cache = root.appending(path: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        let repository = MediaRepository(
            MediaDependencies(
                scope: .account(GalleryIDs.account), homeserver: try ServerName("example.org"), generation: .authenticated,
                transfers: EchoingTransfers(), cache: DiskMediaCache(directory: cache.appending(path: "media", directoryHint: .isDirectory)),
                decoded: DecodedImageCache(caps: DecodedCacheCaps(content: 1 << 20, avatars: 1 << 20)), gate: DecodeGate(), outgoing: NoStagedUploads(),
                temporary: TemporaryPlaintextArea(root: root.appending(path: "tmp", directoryHint: .isDirectory), processID: 1),
                time: ManualTimeSource().timeSource))
        return CountingMediaFiles(repository: repository)
    }

    /// The subscriptions given out, in order.
    var subscribed: [SubscriptionID] {
        counts.withLock { $0.subscribed }
    }

    /// The subscriptions released, in order, a second release of one included.
    var released: [SubscriptionID] {
        counts.withLock { $0.released }
    }

    /// Subscribes with the repository and counts the subscription.
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer) async -> MediaSubscription {
        let subscription = await repository.subscribe(request, for: consumer)
        counts.withLock { $0.subscribed.append(subscription.id) }
        return subscription
    }

    /// Subscribes with the repository under `standing`, counted as any subscription.
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer, while standing: SubscriptionStanding) async -> MediaSubscription {
        let subscription = await repository.subscribe(request, for: consumer, while: standing)
        counts.withLock { $0.subscribed.append(subscription.id) }
        return subscription
    }

    /// Counts the release and releases with the repository.
    func release(_ subscription: MediaSubscription) async {
        counts.withLock { $0.released.append(subscription.id) }
        await repository.release(subscription)
    }

    /// Passes the user's request on.
    func requestDownload(_ key: MediaResourceKey) async {
        await repository.requestDownload(key)
    }

    /// Opens through the repository.
    func open(_ media: CachedMedia) async throws(MediaFailure) -> Plaintext {
        try await repository.open(media)
    }

    /// Opens under a name through the repository.
    func open(_ media: CachedMedia, named name: SafeFileName) async throws(MediaFailure) -> Plaintext {
        try await repository.open(media, named: name)
    }
}

/// The subscriptions a `CountingMediaFiles` gave out and got back.
private struct MediaFileCounts {
    /// Given out, in order.
    var subscribed: [SubscriptionID] = []
    /// Released, in order.
    var released: [SubscriptionID] = []
}
