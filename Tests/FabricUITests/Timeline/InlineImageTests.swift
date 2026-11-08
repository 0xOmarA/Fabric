import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import ImageIO
import Testing

/// Inline pictures and received custom emotes in message text (ES 1.7.4, 1.8.5, `image_packs.md`): each is fetched
/// through the media repository at the plain thumbnail bucket of its slot, drawn into the slot once it arrives over a
/// placeholder until then, named by a tooltip (an emote's title, else the alt text), and released with the text that
/// showed it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InlineImageTests {
    /// A message with a custom emote, as the specification's example sends it.
    static let emoteHTML = #"hi <img data-mx-emoticon src="mxc://s/a" alt="a waving cat" title="cat_wave" height="32">"#
    /// The source of `emoteHTML`'s emote.
    static let emoteSource = "mxc://s/a"
    /// An `img` whose source is a web URL, which Fabric must never fetch.
    static let webImageHTML = #" and <img src="https://evil.test/x.png" alt="x">"#
    /// An inline picture with alt text.
    static let pictureHTML = #"look <img src="mxc://s/p" alt="a photo of the bay" width="40" height="20">"#
    /// A second, different inline picture.
    static let secondPictureHTML = #" <img src="mxc://s/p" alt="p" width="40" height="20">"#
    /// A received `m.room.message` content holding `emoteHTML`'s emote.
    static let emoteContent = #"{"msgtype":"m.text","body":"hi :cat_wave:","format":"org.matrix.custom.html","formatted_body":"hi <img data-mx-emoticon src=\"mxc://s/a\" alt=\"cat\" title=\"cat_wave\" height=\"32\">"}"#
    /// The image the request test asks for.
    static let requestSource = "mxc://s/a"

    /// The prepared text of `html` at 400 points.
    static func prepared(_ html: String) throws -> PreparedText {
        TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: RichContent.document(html: html), width: try LayoutWidth(points: 400), style: .standard, names: NoMentionNames(),
                details: .allCollapsed))
    }

    /// The slot of the first inline image of `text`.
    static func slot(in text: PreparedText) throws -> CGRect {
        let decoration = try #require(text.decorations.first { if case .inlineImage = $0.kind { true } else { false } })
        let rect = try #require(decoration.rects.first)
        return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }

    /// A text view sized to `text`, taking images from `source` at scale 2.
    static func view(showing text: PreparedText, source: RecordingInlineImages) -> MessageTextView {
        let view = MessageTextView(frame: NSRect(x: 0, y: 0, width: text.size.width, height: text.size.height))
        view.appearance = NSAppearance(named: .aqua)
        view.inlineImages = TimelineInlineImages(source: source, scale: 2)
        view.show(text)
        return view
    }

    /// The sRGB components of the pixel at `point` (view coordinates, top-left origin) of `view` drawn into a bitmap.
    static func pixel(at point: CGPoint, of view: NSView) throws -> [Double] {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let color = try #require(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
        return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map(Double.init)
    }

    /// A solid red 8 × 8 image, decoded from a PNG, as the repository would deliver it.
    static func red() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR4nGP4z8DwHx9mGBkKAMLXf4EvceABAAAAAElFTkSuQmCC"))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// A received emote is asked for once, at its slot's longer side in pixels, and its decoded image is drawn in the
    /// slot instead of the placeholder.
    @Test func receivedCustomEmoteDrawsItsDecodedImageInTheReservedRect() throws {
        // Arrange
        let text = try Self.prepared(Self.emoteHTML)
        let slot = try Self.slot(in: text)
        let source = RecordingInlineImages(delivering: try Self.red())

        // Act
        let view = Self.view(showing: text, source: source)
        let centre = try Self.pixel(at: CGPoint(x: slot.midX, y: slot.midY), of: view)

        // Assert
        #expect(source.subscribed.map(\.source.rawValue) == [Self.emoteSource])
        #expect(source.pixels == [Int((max(slot.width, slot.height) * 2).rounded(.up))])
        #expect(centre[0] > 0.9 && centre[1] < 0.3 && centre[2] < 0.3 && centre[3] > 0.9, "\(centre)")
    }

    /// Until an image arrives, and for good when it fails (nothing is delivered), the slot shows the grey placeholder;
    /// an `img` whose source is not `mxc` is never asked for.
    @Test func inlineImageShowsPlaceholderUntilDeliveredAndAfterFailure() throws {
        // Arrange
        let text = try Self.prepared(Self.emoteHTML + Self.webImageHTML)
        let slot = try Self.slot(in: text)
        let source = RecordingInlineImages(delivering: nil)

        // Act
        let view = Self.view(showing: text, source: source)
        let centre = try Self.pixel(at: CGPoint(x: slot.midX, y: slot.midY), of: view)

        // Assert
        #expect(source.subscribed.map(\.source.rawValue) == [Self.emoteSource])
        #expect(!view.hasInlineImage(try MxcUri(Self.emoteSource)))
        #expect(centre[3] > 0.05, "\(centre)")
        #expect(abs(centre[0] - centre[1]) < 0.05 && abs(centre[1] - centre[2]) < 0.05, "\(centre)")
    }

    /// Hovering a custom emote shows its title, the pack shortcode.
    @Test func customEmoteTooltipShowsItsTitle() throws {
        // Arrange
        let text = try Self.prepared(Self.emoteHTML)
        let slot = try Self.slot(in: text)

        // Act
        let view = Self.view(showing: text, source: RecordingInlineImages(delivering: nil))

        // Assert
        #expect(view.toolTip(at: CGPoint(x: slot.midX, y: slot.midY)) == "cat_wave")
        #expect(view.toolTip(at: CGPoint(x: slot.maxX + 40, y: slot.midY)) == nil)
    }

    /// Hovering an inline picture shows its alt text.
    @Test func inlinePictureTooltipShowsItsAlt() throws {
        // Arrange
        let text = try Self.prepared(Self.pictureHTML)
        let slot = try Self.slot(in: text)

        // Act
        let view = Self.view(showing: text, source: RecordingInlineImages(delivering: nil))

        // Assert
        #expect(view.toolTip(at: CGPoint(x: slot.midX, y: slot.midY)) == "a photo of the bay")
    }

    /// A row reused for another item shows no text, which releases every inline image interest of the text it showed,
    /// and an image delivered afterwards is not kept.
    @Test func inlineImageInterestIsReleasedWhenTheRowIsReused() throws {
        // Arrange
        let text = try Self.prepared(Self.emoteHTML + Self.secondPictureHTML)
        let source = RecordingInlineImages(delivering: nil)
        let view = Self.view(showing: text, source: source)
        let subscribed = source.subscribed.count

        // Act
        view.show(nil)
        source.deliverToAll(try Self.red())

        // Assert
        #expect(subscribed == 2)
        #expect(source.held == 0)
        #expect(!view.hasInlineImage(try MxcUri(Self.emoteSource)))
    }

    /// A text view whose row left the table releases its inline images and forgets them while keeping its text; shown
    /// the same text again (the row is back), it asks for them again and draws what arrives.
    @Test func suspendedInlineImagesAreAskedForAgainWhenTheSameTextReturns() throws {
        // Arrange
        let text = try Self.prepared(Self.emoteHTML)
        let emote = try MxcUri(Self.emoteSource)
        let source = RecordingInlineImages(delivering: try Self.red())
        let view = Self.view(showing: text, source: source)

        // Act
        view.suspendInlineImages()
        let heldWhileOut = source.held
        let imageWhileOut = view.hasInlineImage(emote)
        view.show(text)

        // Assert
        #expect(heldWhileOut == 0)
        #expect(!imageWhileOut)
        #expect(view.text === text)
        #expect(source.held == 1)
        #expect(source.subscribed.map(\.source) == [emote, emote])
        #expect(view.hasInlineImage(emote))
    }

    /// When the timeline stops, the inline image interest of every row it showed is released, and an image delivered
    /// afterwards reaches no row.
    @Test func inlineImageInterestIsReleasedWhenTheTimelineStops() async throws {
        // Arrange
        let room = try RoomId("!emotes:example.org")
        let store = try await ListsStore.make()
        try await store.join(room, name: "Emotes", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$emote", in: room, from: ListsStore.alice, type: "m.room.message", content: Self.emoteContent, at: 1_700_000_100_000)])
        let source = RecordingInlineImages(delivering: nil)
        let inline = TimelineInlineImages(source: source, scale: 2)
        let window = TimelineWindow(store: store, inlineImages: inline)
        _ = await window.show(room)
        await window.run { source.held > 0 }

        // Act
        window.timeline.hide()
        source.deliverToAll(try Self.red())

        // Assert
        #expect(source.subscribed.map(\.source.rawValue) == [Self.emoteSource])
        #expect(source.held == 0)
        #expect(inline.heldCount == 0)
        #expect(inline.statistics.subscriptions == inline.statistics.releases)
        window.close()
        await store.release()
    }

    /// Scrolling a room of 80 emote messages from the live edge to the top and back, twice, holds exactly the inline
    /// image interest of the row views the table has loaded: the rows that leave the table release theirs at once,
    /// even while AppKit keeps their views for reuse (C78), and the same rows ask again when they come back.
    ///
    /// Nothing yields between the steps, so only the rows the first display prepared (at the live edge) have text: the
    /// top of the room holds no interest and every return to the live edge asks for the same images again.
    /// The messages are ten minutes apart, so each starts a run of its own (DESIGN C40) and the room is several screens
    /// tall.
    @Test func inlineImageInterestFollowsTheRowsInTheTableWhileScrolling() async throws {
        // Arrange
        let room = try RoomId("!scroll:example.org")
        let store = try await ListsStore.make()
        try await store.join(room, name: "Emotes", members: [ListsStore.alice])
        try await store.sync((0..<80).map { index in
            ListsMessage(
                "$e\(index)", in: room, from: ListsStore.alice, type: "m.room.message", content: Self.emoteContent(index),
                at: 1_700_000_100_000 + Int64(index) * 600_000)
        })
        let source = RecordingInlineImages(delivering: nil)
        let inline = TimelineInlineImages(source: source, scale: 2)
        let window = TimelineWindow(store: store, inlineImages: inline)
        _ = await window.show(room)
        let table = window.timeline.table
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        let bottom = table.bounds.height - clip.bounds.height
        var steps = [Self.step(window, inline: inline, source: source)]

        // Act
        for y in [0, bottom, 0, bottom] {
            clip.scroll(to: NSPoint(x: 0, y: y))
            window.layout()
            steps.append(Self.step(window, inline: inline, source: source))
        }
        let mostHeld = inline.statistics.mostHeld
        window.close()
        await store.release()

        // Assert
        let atLiveEdge = steps[0].held
        #expect(bottom > 4 * clip.bounds.height)
        #expect(steps.allSatisfy { $0.held == $0.loadedEmoteRows && $0.sourceHeld == $0.held }, "\(steps)")
        #expect(atLiveEdge > 0)
        #expect(steps.map(\.held) == [atLiveEdge, 0, atLiveEdge, 0, atLiveEdge], "\(steps)")
        #expect(source.subscribed.count == 3 * atLiveEdge)
        #expect(mostHeld == atLiveEdge)
        #expect(source.held == 0)
    }

    /// The interest `inline` and `source` hold now and the loaded rows of `window` whose text shows an emote.
    static func step(_ window: TimelineWindow, inline: TimelineInlineImages, source: RecordingInlineImages) -> InlineScrollStep {
        let loaded = window.rowViews().values.filter { view in
            view.textView.text?.decorations.contains { if case .inlineImage = $0.kind { true } else { false } } ?? false
        }
        return InlineScrollStep(held: inline.heldCount, loadedEmoteRows: loaded.count, sourceHeld: source.held)
    }

    /// A received `m.room.message` content holding one custom emote whose source is numbered `index`.
    static func emoteContent(_ index: Int) -> String {
        #"{"msgtype":"m.text","body":":e\#(index):","format":"org.matrix.custom.html","formatted_body":"<img data-mx-emoticon src=\"mxc://s/e\#(index)\" alt=\"e\#(index)\" title=\"e\#(index)\" height=\"32\">"}"#
    }

    /// The repository is asked for the plain server thumbnail of the content bucket that covers the slot, fetched
    /// automatically at visible priority (an inline image is never encrypted).
    @Test func inlineImageRequestIsThePlainThumbnailBucketOfItsRect() throws {
        // Arrange
        let mxc = try MxcUri(Self.requestSource)
        let image = InlineImage(source: mxc, alt: UserText("cat"), kind: .customEmote(title: UserText("cat_wave")))
        let target = try TargetPixels(36)

        // Act
        let request = try #require(RepositoryInlineImages.request(for: image, pixels: 36))
        let large = try #require(RepositoryInlineImages.request(for: image, pixels: 500))

        // Assert
        #expect(request.key == (try MediaResourceKey(source: .plain(mxc), variant: .serverThumbnail(ThumbnailBucket.fitting(target, role: .content), .still))))
        #expect(request.key == (try MediaResourceKey(source: .plain(mxc), variant: .serverThumbnail(.scale320x240, .still))))
        #expect(large.key == (try MediaResourceKey(source: .plain(mxc), variant: .serverThumbnail(.scale640x480, .still))))
        #expect(request.role == .content)
        #expect(request.target == .image(target))
        #expect(request.priority == .visible)
        #expect(request.demand == .automatic)
    }
}

/// An inline image source that records what is asked for and released, and delivers a fixed image at once when given
/// one.
@MainActor
final class RecordingInlineImages: InlineImageSource {
    /// The image delivered on subscription, if any.
    let image: CGImage?
    /// The images asked for, in order.
    private(set) var subscribed: [InlineImage] = []
    /// The pixel sizes asked for, in order.
    private(set) var pixels: [Int] = []
    /// The tokens released.
    private(set) var released: [MediaInterestToken] = []
    /// Where each subscription delivers.
    private var deliveries: [(CGImage) -> Void] = []

    /// A source delivering `image` at once, or nothing.
    init(delivering image: CGImage?) {
        self.image = image
    }

    /// The subscriptions not yet released.
    var held: Int {
        subscribed.count - released.count
    }

    /// Records the subscription and delivers the fixed image, if any.
    func subscribe(_ image: InlineImage, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        subscribed.append(image)
        self.pixels.append(pixels)
        deliveries.append(deliver)
        if let fixed = self.image {
            deliver(fixed)
        }
        return MediaInterestToken(value: UInt64(subscribed.count))
    }

    /// Records the release.
    func release(_ token: MediaInterestToken) {
        released.append(token)
    }

    /// Delivers `image` to every subscription ever made, released or not, as a late answer would.
    func deliverToAll(_ image: CGImage) {
        for deliver in deliveries {
            deliver(image)
        }
    }
}

/// What one scroll step of the timeline held: the timeline's inline image interest, the loaded rows showing an emote,
/// and the interest the source still holds.
struct InlineScrollStep: CustomStringConvertible {
    /// Interest the timeline's inline images hold.
    let held: Int
    /// Loaded row views whose text shows an emote.
    let loadedEmoteRows: Int
    /// Subscriptions the source has not seen released.
    let sourceHeld: Int

    /// The three counts, for a failure message.
    var description: String {
        "held \(held), rows \(loadedEmoteRows), source \(sourceHeld)"
    }
}
