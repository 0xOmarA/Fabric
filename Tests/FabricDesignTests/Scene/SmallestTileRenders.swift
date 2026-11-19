import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricMedia
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// Picture tiles at the smallest size a row gives them, 48 pt on each side (`MediaReservation.smallestSide`, DESIGN C42;
/// the lead's ask of 2026-11-16: "DESIGN says a tile's short side is at least 60 pt and the code's smallest is 48; say
/// which the Slack reference supports and change the other, with a render at the smallest size"). In Design Review, Ava
/// sends three pictures of 20 × 16 pixels: one drawn, one declared larger than the automatic download limit with no
/// thumbnail (Load), and one whose file the server does not have (Try Again). Each box is 48 × 48 pt and its button
/// stays inside it; the drawn picture is 20 × 16 pt at the box's leading top, never stretched (the lead's decision of
/// 2026-11-17: "the PICTURE is drawn at its own size, at the leading top of its box, never stretched").
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SmallestTileRenders {
    /// The three pictures: their names, and what the message declares or names.
    enum Tiny: String, CaseIterable {
        /// Drawn.
        case drawn = "tiny.png"
        /// Declared at 8 MB, over the 5 MB limit, with no thumbnail: Load.
        case overLimit = "tiny large.png"
        /// A file the server does not have: Try Again.
        case missing = "tiny missing.png"
    }

    /// The three tiles at 48 × 48 pt, in light and dark.
    @Test func picturesAtTheSmallestTileSize() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "smallest-tile")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, at: .liveEnd, in: session)
            let window = try #require(scene.composition.window)
            var sent: [Tiny: EventId] = [:]
            for (index, tiny) in Tiny.allCases.enumerated() {
                let content = try Self.content(of: tiny, index: index, corpus: corpus)
                sent[tiny] = try await corpus.peerSends(content, type: "m.room.message", from: .ava, in: room)
            }
            try await scene.settle("each tiny tile drawn, offering Load, or failed") {
                Tiny.allCases.allSatisfy { tiny in
                    sent[tiny].flatMap { ActionsRenders.row(of: $0, in: window.timeline) }.map { Self.settled($0.mediaBox.shown) } == true
                }
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "smallest-tile", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            var tiles: [Tiny: SmallestTile] = [:]
            for tiny in Tiny.allCases {
                guard let event = sent[tiny], let row = ActionsRenders.row(of: event, in: window.timeline) else {
                    continue
                }
                row.layoutSubtreeIfNeeded()
                let box = row.mediaBox
                tiles[tiny] = SmallestTile(
                    size: row.mediaFrame?.size, shown: TileKind(box.shown),
                    buttonInside: box.action.isHidden ? nil : box.bounds.contains(box.action.frame),
                    picture: box.pictureFrame,
                    leadingTop: box.pictureFrame.map { NSPoint(x: box.bounds.minX, y: box.bounds.maxY - $0.height) == $0.origin })
            }
            return SmallestTileRun(outputs: outputs, tiles: tiles)
        }

        // Assert
        #expect(run.value.outputs.count == 2)
        for tiny in Tiny.allCases {
            let tile = run.value.tiles[tiny]
            #expect(tile?.size == CGSize(width: 48, height: 48), "\(tiny.rawValue)'s tile is \(String(describing: tile?.size))")
        }
        #expect(run.value.tiles[.drawn]?.shown == .picture)
        let drawn = run.value.tiles[.drawn]?.picture?.size
        #expect(drawn == CGSize(width: 20, height: 16), "the 20 × 16 picture is drawn at \(String(describing: drawn))")
        #expect(run.value.tiles[.drawn]?.leadingTop == true, "the picture is not at its box's leading top")
        #expect(run.value.tiles[.overLimit]?.shown == .needsLoad)
        #expect(run.value.tiles[.missing]?.shown == .failed)
        #expect(run.value.tiles[.overLimit]?.buttonInside == true, "Load runs past its 48 pt tile")
        #expect(run.value.tiles[.missing]?.buttonInside == true, "Try Again runs past its 48 pt tile")
    }

    /// Whether `shown` is a tile's end: the picture, Load, or why not.
    static func settled(_ shown: MediaTileShown) -> Bool {
        TileKind(shown) != .waiting
    }

    /// The content of `tiny`: an encrypted picture of 20 × 16 pixels (Design Review is encrypted), hosted, or declared
    /// larger than it is, or naming a file the server does not have.
    static func content(of tiny: Tiny, index: Int, corpus: DesignCorpus) throws -> JSONValue {
        let file = CorpusFile.photo(seed: 81 + index, width: 20, height: 16)
        let hosted = try HostedCorpusFile.host(
            file, named: tiny.rawValue, on: try corpus.world(of: .ava).routes.media, encrypted: true, seed: 8_100 + UInt64(index))
        var location = hosted.location.value
        if tiny == .missing, case .object(var described) = location {
            let server = hosted.uri.dropFirst("mxc://".count).prefix { $0 != "/" }
            described["url"] = .string("mxc://\(server)/never-uploaded-tiny-picture")
            location = .object(described)
        }
        let size = tiny == .overLimit ? 8 << 20 : hosted.size
        let info: JSONObject = [
            "mimetype": .string(file.mimeType), "size": .number(JSONNumber(size)), "w": .number(JSONNumber(20)), "h": .number(JSONNumber(16)),
        ]
        var content: JSONObject = [
            "msgtype": "m.image", "body": .string(tiny.rawValue), "filename": .string(tiny.rawValue), "info": .object(info),
        ]
        content[hosted.location.key] = location
        return .object(content)
    }
}

/// What a tile shows, as the render run reads it.
enum TileKind: Sendable, Equatable {
    /// The picture.
    case picture
    /// The blurred preview or the tile with the name.
    case waiting
    /// Load.
    case needsLoad
    /// Why not.
    case failed

    /// The kind of `shown`: a tile state this render does not name (an animation) reads as waiting, so the render
    /// fails on it rather than stops compiling.
    init(_ shown: MediaTileShown) {
        if case .picture = shown {
            self = .picture
        } else if case .needsLoad = shown {
            self = .needsLoad
        } else if case .failed = shown {
            self = .failed
        } else {
            self = .waiting
        }
    }
}

/// What the render run read of one tile.
struct SmallestTile: Sendable {
    /// The tile's size in its row.
    let size: CGSize?
    /// What it shows.
    let shown: TileKind
    /// Whether its Load or Try Again lies inside it; nil without a button.
    let buttonInside: Bool?
    /// Where its picture is drawn; nil without one.
    let picture: NSRect?
    /// Whether the picture is at the box's leading top; nil without one.
    let leadingTop: Bool?
}

/// The renders and the tiles.
struct SmallestTileRun: Sendable {
    /// The renders, light and dark.
    let outputs: [RenderOutput]
    /// The tiles.
    let tiles: [SmallestTileRenders.Tiny: SmallestTile]
}
