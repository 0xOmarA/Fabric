import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Closing a conversation frees its timeline (C77, C78, ES-B13, BB 6.4; CR-W13-170): no timeline controller, timeline
/// model, media source or task of any of them outlives the window or the room it served, through the production
/// composition (`AppScene`).
///
/// The window's timeline controller owns its table, the table owns its row views, and each row view keeps the
/// configuration it shows, whose handler is the controller. A strong handler closed a cycle that kept a quit window's
/// controller alive with the last timeline it showed and that timeline's four `model` listeners. The session's media
/// sources (the timeline's image rows, its inline images, the room list's avatars) each read a subscription in a task
/// that held the source across the read, so a source that had answered a row stayed alive with that task. The scene's
/// clock counts every task of the composition, so a listener that outlives its window is a live task at the end. Each
/// wait ends at an event or fails as soon as the scene rests.
@MainActor
@Suite(.scratchDirectory)
struct ClosedTimelineReleaseCompositionTests {
    /// A window that showed a room with an avatar and a row of every kind (text, an image, a custom emote, a sticker, a
    /// video, a file, a voice message, a location and a poll), and came to rest, frees its timeline controller, that
    /// room's timeline model and the session's three media sources once the app quit and the composition is gone, and no
    /// tracked task of the app is alive at the end.
    @Test func quittingAWindowThatShowedARoomFreesItsTimelineAndLeavesNoTaskAlive() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(
            rooms: 1, messages: 2, extra: Self.otherKinds + Self.pictures, state: [0: [Self.roomAvatar]])
        let scene = try #require(open).scene
        let rooms = try #require(open).rooms

        // Act
        let closed = try await Self.showRoomRestAndQuit(try #require(open))
        open = nil
        let rested = await scene.rest()
        let live = scene.time.activity.snapshot?.live

        // Assert
        #expect(closed.shown.kinds == RowKinds.every)
        #expect(closed.shownRoom == rooms.first)
        #expect(closed.asked == MediaAsked(images: true, inlineImages: true, avatars: true))
        #expect(closed.restedBeforeQuit == .resting)
        #expect(closed.end == .quit)
        #expect(rested == .resting)
        #expect(closed.controller.isFreed)
        #expect(closed.model.isFreed)
        #expect(closed.sources.images.isFreed)
        #expect(closed.sources.inlineImages.isFreed)
        #expect(closed.sources.avatars.isFreed)
        #expect(closed.keptBeforeQuit > 0, "the window kept no picture to free")
        #expect(closed.sources.keptPictures.isFreed)
        #expect(live == 0, "\(scene.restReport)")
    }

    /// A window whose composer held a custom emoji, quit: the session's inline image source is freed. The composer's field
    /// outlives its composer, window and session (AppKit keeps it), so it holds the source weakly and its composer ends
    /// the field's emote subscriptions as it goes.
    ///
    /// Breakage (recorded 2026-11-17, the image packs branch before this fix): the field held the source strongly, the
    /// source outlived the quit, and `quittingAWindowThatShowedARoomFreesItsTimelineAndLeavesNoTaskAlive` failed with it.
    @Test func quittingAWindowWhoseComposerHeldACustomEmojiFreesTheInlineImageSource() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 1)
        let scene = try #require(open).scene

        // Act
        let ended = try await Self.quit(try #require(open)) { open in
            try await open.showRoomWithRows(open.rooms[0])
            let field = try #require(open.window.pane.composer?.textView)
            let url = try MxcUri(Self.emoteSource)
            field.insertEmote(ImagePackImage(shortcode: "release_wave", url: url, body: "a waving cat"), replacing: NSRange(location: 0, length: 0))
            await open.scene.settle { open.scene.transport.urls.contains { $0.contains("release-wave") } }
            return ShownSurface(asked: open.scene.transport.urls.contains { $0.contains("release-wave") }, heldOpen: 0, heldClosed: 0)
        }
        open = nil
        let rested = await scene.rest()

        // Assert
        #expect(ended.shown.asked, "the composer's emoji asked for no picture")
        #expect(rested == .resting)
        #expect(ended.composer.isFreed)
        #expect(ended.source.isFreed)
    }

    /// The sticker picker reads its pictures through the window's wrapper of the session's source, which holds nothing once
    /// the picker closed, and the session's source is freed when the app quits after it.
    @Test func quittingAfterTheStickerPickerClosedFreesTheInlineImageSource() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.packState]])
        let scene = try #require(open).scene

        // Act
        let ended = try await Self.quit(try #require(open)) { open in
            await open.waitUntilOwned()
            try await open.showRoomWithRows(open.rooms[0])
            let window = open.window
            let picker = try await StickerPickerCompositionTests.openStickers(in: open)
            await open.scene.settle { window.inlineImages.held > 0 }
            let heldOpen = window.inlineImages.held
            await open.scene.settled { picker.close() }
            await open.scene.settle { window.stickerPicker == nil && window.inlineImages.held == 0 }
            return ShownSurface(asked: true, heldOpen: heldOpen, heldClosed: window.inlineImages.held)
        }
        open = nil
        _ = await scene.rest()

        // Assert
        #expect(ended.shown.heldOpen > 0, "the picker's pictures did not go through the window")
        #expect(ended.shown.heldClosed == 0)
        #expect(ended.source.isFreed)
    }

    /// The packs sheet reads its pack photos through the window's wrapper of the session's source, which holds nothing once
    /// the sheet closed, and the session's source is freed when the app quits after it.
    @Test func quittingAfterThePacksSheetClosedFreesTheInlineImageSource() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.packState]]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.image_pack.rooms", content: #"{"rooms":{"!room0:fabric.test":{"party":{}}}}"#, in: account.key)
        }
        let scene = try #require(open).scene

        // Act
        let ended = try await Self.quit(try #require(open)) { open in
            await open.waitUntilOwned()
            try await open.showRoomWithRows(open.rooms[0])
            let window = open.window
            let picker = try await StickerPickerCompositionTests.openStickers(in: open)
            let menu = try #require(picker.pickerView.tabs.last?.menu)
            let manage = try #require(menu.items.firstIndex { $0.title == "Manage Packs…" })
            await open.scene.settled { menu.performActionForItem(at: manage) }
            await open.scene.settle { if case .managePacks? = window.form?.kind { window.inlineImages.held > 0 } else { false } }
            let heldOpen = window.inlineImages.held
            let sheet = try #require(window.form?.window.contentViewController as? ManagePacksViewController)
            await open.scene.settled { sheet.cancelOperation(nil) }
            await open.scene.settle { window.form == nil && window.inlineImages.held == 0 }
            return ShownSurface(asked: true, heldOpen: heldOpen, heldClosed: window.inlineImages.held)
        }
        open = nil
        _ = await scene.rest()

        // Assert
        #expect(ended.shown.heldOpen > 0, "the sheet's pack photos did not go through the window")
        #expect(ended.shown.heldClosed == 0)
        #expect(ended.source.isFreed)
    }

    /// An emoji picture no other test asks for, so the composer's request for it is seen.
    static let emoteSource = "mxc://fabric.test/release-wave"
    /// The room's pack: a photo and one sticker.
    static let packState = SceneState(
        type: "m.room.image_pack",
        content: #"{"pack":{"display_name":"Party","usage":["sticker"],"avatar_url":"mxc://fabric.test/party-face"},"images":{"wave":{"url":"mxc://fabric.test/release-sticker","body":"Waving hand"}}}"#,
        stateKey: "party")

    /// Runs `use` on `open`, quits the app, and returns what `use` saw with weak references to the shown composer and the
    /// session's inline image source; nothing else of the window is held past this call.
    private static func quit(_ open: OpenWindow, _ use: (OpenWindow) async throws -> ShownSurface) async throws -> QuitAfterUse {
        let shown = try await use(open)
        let composer = WeakObject<AnyObject>(open.window.pane.composer)
        let source = WeakObject<AnyObject>(open.session.inlineImages)
        _ = await open.scene.quit(open.composition, run: open.run)
        return QuitAfterUse(shown: shown, composer: composer, source: source)
    }

    /// Opening another room closes the room shown: its timeline model is freed while the window stays open, and once the
    /// window rests the app runs exactly as many model tasks as it did with the first room open, so a closed room
    /// leaves no listener behind.
    @Test func openingAnotherRoomFreesTheClosedRoomsTimelineAndItsTasks() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 5)
        let tasks = open.scene.system.census.counter(CensusName("tasks.modelTasks"))
        try await open.showRoomWithRows(open.rooms[0])
        let restedOnFirst = await open.scene.rest()
        let firstRoom = open.window.timeline.model?.room
        let first = WeakObject(open.window.timeline.model)
        let tasksWithFirstOpen = tasks.current

        // Act
        try await open.showRoomWithRows(open.rooms[1])
        let restedOnSecond = await open.scene.rest()
        let tasksWithSecondOpen = tasks.current
        let shownRoom = open.window.timeline.model?.room
        let firstFreed = first.isFreed
        await open.close()

        // Assert
        #expect(restedOnFirst == .resting)
        #expect(restedOnSecond == .resting)
        #expect(firstRoom == open.rooms[0])
        #expect(shownRoom == open.rooms[1])
        #expect(firstFreed)
        #expect(tasksWithSecondOpen == tasksWithFirstOpen)
    }

    /// Opening another room closes a room that showed an image row, a sticker and a custom emote: its timeline model is
    /// freed while the window stays open, the window holds no image or inline image interest, the session's image and
    /// inline image sources run no task, and once the repository's 2 s linger for the abandoned downloads has passed no
    /// tracked task is alive that was not alive on the text room before, task by task by name, so the closed room's media
    /// reads ended. A task of the text room that ends meanwhile is no leak: the health banner's delivery hold, which
    /// waits 2 s before it shows new delivery facts, is pending on the text room and ends in the 3 s the test lets pass.
    @Test func closingARoomWithPicturesFreesItsTimelineAndEndsItsMediaReads() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 5, extra: Self.otherKinds + Self.pictures)
        let window = open.window
        let session = open.session
        try await open.showRoomWithRows(open.rooms[1])
        let onText = await SceneTasks.read(open, session)
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { window.mediaInterest.held > 1 && window.inlineImages.held > 0 }
        let onPictures = await SceneTasks.read(open, session)
        let pictures = WeakObject(window.timeline.model)

        // Act
        try await open.showRoomWithRows(open.rooms[1])
        let back = await SceneTasks.read(open, session)
        let heldBack = [window.mediaInterest.held, window.inlineImages.held]
        let picturesFreed = pictures.isFreed
        await open.scene.time.advance(by: .seconds(3))
        let afterLinger = await SceneTasks.read(open, session)
        let report = open.scene.restReport
        await open.close()

        // Assert
        #expect([onText.rested, onPictures.rested, back.rested, afterLinger.rested] == [.resting, .resting, .resting, .resting])
        #expect(onPictures.sourceTasks >= 3, "the room with pictures read no media")
        #expect(heldBack == [0, 0])
        #expect(back.sourceTasks == 0)
        #expect(picturesFreed)
        let outlived = SceneTasks.outlived(afterLinger.names, baseline: onText.names)
        #expect(outlived.isEmpty, "alive after the linger and not on the text room: \(outlived) | \(report)")
    }

    /// The release check compares tasks by name: a task alive after the linger whose name was not alive before is
    /// reported, and so is one more task of a name the baseline had; a task of the baseline that ended is not.
    @Test func aTaskAliveOnlyAfterTheLingerIsReportedByName() {
        // Arrange
        let baseline = ["model", "model", "health.deliveryHold", "owner.loop"]
        let later = ["model", "owner.loop", "model", "media.read", "owner.loop"]

        // Act
        let outlived = SceneTasks.outlived(later, baseline: baseline)

        // Assert
        #expect(outlived == ["media.read", "owner.loop"])
    }

    /// Showing a status in place of the account (a failed start, an unreadable store) hides the room shown: the window
    /// holds no image or inline image interest and the session's image and inline image sources run no task.
    @Test func showingAStatusInPlaceOfTheAccountEndsTheShownRoomsMediaReads() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2, extra: Self.pictures)
        let window = open.window
        let session = open.session
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { window.mediaInterest.held > 0 && window.inlineImages.held > 0 }
        let shown = await SceneTasks.read(open, session)

        // Act
        window.showStatus(AppCopy.storeUnavailable)
        let hidden = await SceneTasks.read(open, session)
        let heldHidden = [window.mediaInterest.held, window.inlineImages.held]
        let shownModel = window.timeline.model
        await open.close()

        // Assert
        #expect([shown.rested, hidden.rested] == [.resting, .resting])
        #expect(shown.sourceTasks >= 2, "the room read no media")
        #expect(heldHidden == [0, 0])
        #expect(shownModel == nil)
        #expect(hidden.sourceTasks == 0)
    }

    /// The first room's avatar (`m.room.avatar`), which its room list row asks the session's avatar source for.
    static let roomAvatar = SceneState(type: "m.room.avatar", content: #"{"url":"mxc://fabric.test/room-face"}"#)

    /// Rows of the other kinds, from Alice in the first room, synced before the pictures so the emote's row stays on
    /// screen: a sticker, whose row asks the session's image source for its picture as an image row does, a video, a
    /// file and a voice message (fetched only when the user asks), a location and a poll.
    static let otherKinds: [SceneMessage] = {
        let room = try! RoomId("!room0:fabric.test")
        let contents: [(id: String, type: String, content: String)] = [
            ("$sticker", "m.sticker", #"{"body":"waving cat","url":"mxc://fabric.test/sticker","info":{"w":200,"h":100,"mimetype":"image/png"}}"#),
            ("$clip", "m.room.message", #"{"msgtype":"m.video","body":"clip.mp4","url":"mxc://fabric.test/clip","info":{"mimetype":"video/mp4","w":640,"h":360,"size":5000,"duration":3000}}"#),
            ("$notes", "m.room.message", #"{"msgtype":"m.file","body":"notes.pdf","url":"mxc://fabric.test/notes","info":{"mimetype":"application/pdf","size":2000}}"#),
            ("$voice", "m.room.message", #"{"msgtype":"m.audio","body":"voice.ogg","url":"mxc://fabric.test/voice","info":{"mimetype":"audio/ogg","duration":2000,"size":900}}"#),
            ("$place", "m.room.message", #"{"msgtype":"m.location","body":"The usual place","geo_uri":"geo:51.5,-0.12"}"#),
            ("$poll", "m.poll.start", #"{"m.text":"Where?","m.poll":{"kind":"m.disclosed","max_selections":1,"question":{"m.text":"Where?"},"answers":[{"m.id":"a","m.text":"Park"}]}}"#),
        ]
        return contents.enumerated().map { index, event in
            SceneMessage(
                room: room, id: "\(event.id):fabric.test", type: event.type, content: event.content, timestamp: 1_700_000_080_000 + Int64(index) * 100)
        }
    }()

    /// An image message, whose row asks the session's image source for its thumbnail, and a message with a custom emote,
    /// whose text asks the session's inline image source for the emote, both from Alice in the first room.
    static let pictures: [SceneMessage] = {
        let room = try! RoomId("!room0:fabric.test")
        return [
            SceneMessage(
                room: room, id: "$beach:fabric.test", type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"beach.png","url":"mxc://fabric.test/beach","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#,
                timestamp: 1_700_000_090_000),
            SceneMessage(
                room: room, id: "$wave:fabric.test", type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"hi :cat_wave:","format":"org.matrix.custom.html","formatted_body":"hi <img data-mx-emoticon src=\"mxc://fabric.test/cat\" alt=\"cat\" title=\"cat_wave\" height=\"32\">"}"#,
                timestamp: 1_700_000_095_000),
        ]
    }()

    /// Shows the sidebar and the first room of `open` with its rows until its image row, its emote and its room list
    /// avatar were asked for, lets the window rest, reads what the test checks afterwards and quits the app. Nothing of
    /// the composition is kept past the return: the window's controller, its timeline and the session's media sources are
    /// referenced only weakly, so once the caller lets `open` go, whatever the app itself still holds stays alive and
    /// nothing else does.
    ///
    /// The sidebar is shown as View › Show Sidebar shows it: the window restores the split view's autosaved state, which
    /// another test may have left collapsed, and a collapsed list makes no row that could ask for an avatar. Its rows
    /// are standard rows, which draw every room's avatar (a compact room row keeps its join-rule glyph, C34).
    private static func showRoomRestAndQuit(_ open: OpenWindow) async throws -> ClosedWindow {
        open.window.split.splitViewItems.first?.isCollapsed = false
        open.session.list.setDensity(.standard)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let session = open.session
        await open.scene.settle { MediaAsked(window: window, session: session) == MediaAsked(images: true, inlineImages: true, avatars: true) }
        open.scene.transport.answer(
            .get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/room-face", status: 200, bytes: Array(MediaCompositionTests.png))
        await open.scene.settle { session.keptPictures.count > 0 }
        let rested = await open.scene.rest()
        let timeline = window.timeline
        let shown = ShownTimeline(kinds: RowKinds(timeline.displayed), room: timeline.model?.room, asked: MediaAsked(window: window, session: session))
        let controller = WeakObject(timeline)
        let model = WeakObject(timeline.model)
        let sources = SessionMediaSources(
            images: WeakObject(session.mediaInterest), inlineImages: WeakObject(session.inlineImages), avatars: WeakObject(session.avatars),
            keptPictures: WeakObject(session.keptPictures))
        let kept = session.keptPictures.count
        let end = await open.scene.quit(open.composition, run: open.run)
        return ClosedWindow(
            shown: shown, restedBeforeQuit: rested, end: end, controller: controller, model: model, sources: sources, keptBeforeQuit: kept)
    }
}

/// The tasks of a scene at rest: every tracked task of the app, and those of the session's image and inline image
/// sources (their reads and the releases that end them).
@MainActor
private struct SceneTasks {
    /// How the rest ended.
    let rested: SceneSettleEnd
    /// The tasks of the session's image and inline image sources.
    let sourceTasks: Int
    /// The names of the app's tracked tasks alive: running, parked at a tracked wait and waiting outside.
    let names: [String]

    /// Lets the scene of `open` rest, then reads its tasks and those of `session`'s sources.
    static func read(_ open: OpenWindow, _ session: AccountSession) async -> SceneTasks {
        let rested = await open.scene.rest()
        return SceneTasks(
            rested: rested,
            sourceTasks: session.mediaInterest.tasksRunning + session.inlineImages.tasksRunning,
            names: open.scene.time.activity.snapshot.map { $0.running + $0.parked + $0.external } ?? [])
    }

    /// The names in `later` beyond their count in `baseline`, in `later`'s order: the tasks alive later that were not
    /// alive in the baseline. A task of the baseline that ended is not one.
    static func outlived(_ later: [String], baseline: [String]) -> [String] {
        var left = Dictionary(baseline.map { ($0, 1) }, uniquingKeysWith: +)
        var extra: [String] = []
        for name in later {
            if let count = left[name], count > 0 {
                left[name] = count - 1
            } else {
                extra.append(name)
            }
        }
        return extra
    }
}

/// Which of the session's media sources a shown room asked: its image row's thumbnail, its emote, its room list avatar.
@MainActor
private struct MediaAsked: Equatable {
    /// Whether the window's timeline registered an image row's interest.
    let images: Bool
    /// Whether the timeline's text holds an inline image's interest.
    let inlineImages: Bool
    /// Whether the room list asked for a room's avatar.
    let avatars: Bool

    /// The answers given.
    init(images: Bool, inlineImages: Bool, avatars: Bool) {
        self.images = images
        self.inlineImages = inlineImages
        self.avatars = avatars
    }

    /// What `window` and `session` asked so far.
    init(window: MainWindowController, session: AccountSession) {
        images = window.mediaInterest.statistics.subscribed > 0
        inlineImages = window.inlineImages.held > 0
        avatars = session.avatars.statistics.subscribed > 0
    }
}

/// What the timeline showed before the quit.
@MainActor
private struct ShownTimeline {
    /// The kinds of the rows shown.
    let kinds: RowKinds
    /// The room shown.
    let room: RoomId?
    /// The media sources the room asked.
    let asked: MediaAsked
}

/// The kinds of row a timeline showed, by name: a message, each media kind, a location and a poll.
private struct RowKinds: Equatable, CustomStringConvertible {
    /// Every kind the room of the quit test shows.
    static let every = RowKinds(names: ["message", "image", "sticker", "video", "file", "audio", "location", "poll"])

    /// The names.
    let names: Set<String>

    /// The kinds named.
    init(names: Set<String>) {
        self.names = names
    }

    /// The kinds of `items`; rows of other kinds (state changes, separators) are left out.
    init(_ items: [TimelineItem]) {
        names = Set(
            items.compactMap { item in
                switch item.content {
                case .message: "message"
                case .media(let media): "\(media.kind)"
                case .location: "location"
                case .poll: "poll"
                default: nil
                }
            })
    }

    /// The names, sorted, for a failed check.
    var description: String {
        names.sorted().joined(separator: ", ")
    }
}

/// Weak references to the shown session's media sources.
@MainActor
private struct SessionMediaSources {
    /// The timeline's image source.
    let images: WeakObject<RepositoryMediaInterest>
    /// The timeline's inline image source.
    let inlineImages: WeakObject<RepositoryInlineImages>
    /// The room list's avatar source.
    let avatars: WeakObject<RepositoryRoomAvatars>
    /// The pictures the window kept (R15).
    let keptPictures: WeakObject<KeptPictures>
}

/// What a quit window left: what it showed and weak references to its timeline controller, the model it showed last and
/// the session's media sources.
@MainActor
private struct ClosedWindow {
    /// What the timeline showed before the quit.
    let shown: ShownTimeline
    /// How the rest before the quit ended.
    let restedBeforeQuit: SceneSettleEnd
    /// How the app's run ended.
    let end: AppRunEnd
    /// The window's timeline controller.
    let controller: WeakObject<TimelineViewController>
    /// The timeline model the controller showed last.
    let model: WeakObject<TimelineModel>
    /// The session's media sources.
    let sources: SessionMediaSources
    /// How many pictures the window kept before the quit.
    let keptBeforeQuit: Int

    /// The room the timeline showed before the quit.
    var shownRoom: RoomId? {
        shown.room
    }

    /// The media sources the room asked before the quit.
    var asked: MediaAsked {
        shown.asked
    }
}

/// What a test saw of a surface before the quit: whether its picture was asked for, and the window's inline image
/// interests while the surface was open and once it closed.
private struct ShownSurface {
    /// Whether the picture was asked for.
    let asked: Bool
    /// The window's interests while open.
    let heldOpen: Int
    /// The window's interests once closed.
    let heldClosed: Int
}

/// What `quit(_:_:)` returns.
@MainActor
private struct QuitAfterUse {
    /// What the test saw.
    let shown: ShownSurface
    /// The composer shown before the quit.
    let composer: WeakObject<AnyObject>
    /// The session's inline image source.
    let source: WeakObject<AnyObject>
}

/// A weak reference, so a test reads whether an object outlived everything the test let go of.
@MainActor
private struct WeakObject<Object: AnyObject> {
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
