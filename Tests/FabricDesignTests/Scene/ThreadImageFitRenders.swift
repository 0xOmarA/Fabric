import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// Pictures in the thread card (the owner's report of 2026-11-16 18:58), rendered over the design corpus through
/// `DesignScene`, light and dark: in Design Review's thread, Ava and Ben reply with a wide screenshot, a tall picture, a
/// tiny one, two pictures sent together, a PDF and a code block, and the card is rendered at the width it opens at and at
/// its narrowest, 320 pt. As Slack's, every picture is scaled down to the card's text column, keeps its proportions, and
/// none runs past the card's edge; the file card and the code block keep to the column too.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadImageFitRenders {
    /// The replies: their names, what they carry, and who sends them.
    static let replies: [(name: String, file: CorpusFile?, text: String?, from: CorpusPerson)] = [
        ("wide screenshot.png", .photo(seed: 71, width: 1_440, height: 600), nil, .ava),
        ("tall.png", .photo(seed: 72, width: 500, height: 1_500), nil, .ben),
        ("tiny.png", .photo(seed: 73, width: 40, height: 30), nil, .ava),
        ("before.png", .photo(seed: 74, width: 800, height: 600), nil, .ben),
        ("after.png", .photo(seed: 75, width: 600, height: 800), nil, .ben),
        ("spacing notes.pdf", .pdf(seed: 76), nil, .ava),
        ("code", nil, "let spacing = SidebarSpacing(rowHeight: 28, sectionGap: 16, leading: 20, trailing: 12, compact: false)", .ben),
    ]

    /// The thread card at the width it opens at and at its narrowest shows every reply inside its column; each render
    /// and composite is written in light and dark.
    @Test func picturesInTheThreadCardFitItsColumnAtEachWidth() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "thread-image-fit")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let room = try #require(manifest.rooms[.designReview])
            let root = try #require(ActionsRenders.threadRoot(in: manifest))
            await scene.show(room, at: .liveEnd, in: session)
            let window = try #require(scene.composition.window)
            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") {
                window.openThread(root, in: timelineKey)
            }
            try await scene.settle("the thread card's root") {
                TimelineItem.contains(row: .item(.event(root)), in: window.threadCard.timeline.displayed)
            }
            var sent: [EventId] = []
            for (index, reply) in Self.replies.enumerated() {
                let content = try Self.content(of: reply, index: index, root: root, corpus: corpus)
                sent.append(try await corpus.peerSends(content, type: "m.room.message", from: reply.from, in: room))
            }
            try await scene.settle("the replies in the thread card") {
                Set(sent.map { TimelineRowID.item(.event($0)) }).isSubset(of: Set(window.threadCard.timeline.displayed.map(\.id)))
            }
            try await scene.settle("every reply laid out inside the card's column") {
                Self.fit(of: sent, in: window.threadCard.timeline, card: window.split.splitView).fitsAll
            }
            var outputs: [RenderOutput] = []
            var fits: [ThreadCardFit] = []
            for (state, width) in [("thread-image-fit", nil), ("thread-image-fit-narrowest", CGFloat(320))] as [(String, CGFloat?)] {
                if let width {
                    await scene.operate("scene.narrowThreadCard") {
                        let split = window.split.splitView
                        split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: split.subviews.count - 2)
                        split.layoutSubtreeIfNeeded()
                    }
                    try await scene.settle("every reply laid out again inside the narrowest card's column") {
                        Self.fit(of: sent, in: window.threadCard.timeline, card: window.split.splitView).fitsAll
                    }
                }
                fits.append(Self.fit(of: sent, in: window.threadCard.timeline, card: window.split.splitView))
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s9", state: state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            return ThreadImageFitRun(outputs: outputs, fits: fits)
        }

        // Assert
        #expect(run.value.outputs.count == 4)
        let narrowest = Int(run.value.fits.last?.cardWidth ?? 0)
        #expect(abs(narrowest - 324) <= 1, "the narrowest card's item, the card's 320 pt and its 4 pt trailing gutter, is \(narrowest) pt")
        for fit in run.value.fits {
            let width = Int(fit.cardWidth)
            let rows = fit.rows
            #expect(rows == Self.replies.count, "\(rows) replies on the card's table at \(width) pt")
            let overflowing = fit.overflowing.joined(separator: ", ")
            #expect(overflowing.isEmpty, "at \(width) pt these run past the column: \(overflowing)")
        }
    }

    /// The content of `reply` as a thread reply to `root`: a hosted, encrypted file (Design Review is encrypted) or text.
    static func content(
        of reply: (name: String, file: CorpusFile?, text: String?, from: CorpusPerson), index: Int, root: EventId, corpus: DesignCorpus
    ) throws -> JSONValue {
        let relation: JSONValue = [
            "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true,
            "m.in_reply_to": ["event_id": .string(root.rawValue)],
        ]
        guard let file = reply.file else {
            let text = reply.text ?? ""
            return [
                "msgtype": "m.text", "body": .string(text), "format": "org.matrix.custom.html",
                "formatted_body": .string("<pre><code>\(text)</code></pre>"), "m.relates_to": relation,
            ]
        }
        let hosted = try HostedCorpusFile.host(
            file, named: reply.name, on: try corpus.world(of: reply.from).routes.media, encrypted: true, seed: 7_000 + UInt64(index))
        var info: JSONObject = ["mimetype": .string(file.mimeType), "size": .number(JSONNumber(hosted.size))]
        if let pixels = file.pixelSize {
            info["w"] = .number(JSONNumber(pixels.width))
            info["h"] = .number(JSONNumber(pixels.height))
        }
        let msgtype = file.pixelSize == nil ? "m.file" : "m.image"
        var content: JSONObject = [
            "msgtype": .string(msgtype), "body": .string(reply.name), "filename": .string(reply.name), "info": .object(info),
            "m.relates_to": relation,
        ]
        content[hosted.location.key] = hosted.location.value
        return .object(content)
    }

    /// What of `events`' rows in `timeline` runs past the text column: tiles, marks and text frames.
    static func fit(of events: [EventId], in timeline: TimelineViewController, card split: NSSplitView) -> ThreadCardFit {
        var rows = 0
        var overflowing: [String] = []
        for (index, event) in events.enumerated() {
            guard let row = ActionsRenders.row(of: event, in: timeline) else {
                continue
            }
            rows += 1
            row.layoutSubtreeIfNeeded()
            let columnEnd = TimelineRowMetrics.textLeading + TimelineRowMetrics.textWidth(inTableOf: row.bounds.width) + 0.5
            let name = replies[index].name
            if let tile = row.mediaFrame, tile.maxX > columnEnd {
                overflowing.append("\(name)'s tile")
            }
            if row.drawnMarks.contains(where: { $0.frame.maxX > columnEnd }) {
                overflowing.append("a mark of \(name)")
            }
            if row.textFrames.contains(where: { $0.maxX > columnEnd }) {
                overflowing.append("the text of \(name)")
            }
        }
        return ThreadCardFit(cardWidth: split.subviews.last?.frame.width ?? 0, rows: rows, expected: events.count, overflowing: overflowing)
    }
}

/// What one width of the card showed.
struct ThreadCardFit: Sendable {
    /// The right card's width.
    let cardWidth: CGFloat
    /// The replies on the table.
    let rows: Int
    /// The replies sent.
    let expected: Int
    /// What ran past the column.
    let overflowing: [String]

    /// Whether every reply is on the table and nothing runs past the column.
    var fitsAll: Bool {
        rows == expected && overflowing.isEmpty
    }
}

/// The renders and what each width showed.
struct ThreadImageFitRun: Sendable {
    /// The renders, light and dark per width.
    let outputs: [RenderOutput]
    /// Each width's fit.
    let fits: [ThreadCardFit]
}
