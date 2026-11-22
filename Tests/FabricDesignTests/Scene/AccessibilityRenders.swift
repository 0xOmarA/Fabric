import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// DESIGN.md 3.0's `largestTextStepNeverClips` (2.2, 3.32.7) over set E's text steps: the assembled main window, with
/// Design Review's conversation and its message box and then its thread in the right card, rendered at the smallest
/// step (`t1`, 11 pt body) and the largest (`t7`, 30 pt), in light and dark. The transcript, the composer and the right
/// card follow the step; every text run's sidecar frame holds the text it draws, no run overlaps another view's, the
/// avatar column stays 36 pt and the body wraps inside its card. Text checks read the sidecars, never the pictures.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccessibilityRenders {
    /// The steps rendered: the smallest and the largest of `TranscriptScale`, with set E's variant names.
    nonisolated static let steps: [(variant: String, scale: TranscriptScale)] = [("t1", .size11), ("t7", .size30)]

    /// At each step, the conversation with its message box and the thread beside it, light and dark, draw nothing
    /// clipped.
    @Test(arguments: [0, 1])
    func largestTextStepNeverClips(_ step: Int) async throws {
        // Arrange
        let (variant, scale) = Self.steps[step]
        let folder = try DesignRenders.folder(named: "a11y-text-\(variant)")
        let size = try TextSize(points: Double(scale.bodyPointSize))

        // Act
        let run = try await DesignScene.run(seeding: AssembledWindowRenders.parts, beforeLaunch: { scene in
            scene.parts.preferences.textSize = size
        }) { scene, corpus in
            let manifest = corpus.manifest
            let designReview = try #require(manifest.rooms[.designReview])
            let root = try #require(ActionsRenders.threadRoot(in: manifest))
            let window = try #require(scene.composition.window)
            var outputs: [RenderOutput] = []
            await scene.show(designReview, in: corpus.session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            outputs += try await Self.renderBoth("design-review", variant: variant, scale: scale, in: scene, into: folder)
            await scene.show(designReview, at: .around(root), in: corpus.session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") { window.openThread(root, in: timelineKey) }
            try await scene.settle("the thread card's root and replies, each with its text") {
                window.threadCard.timeline.displayed.count >= 5 && AssembledWindowRenders.messagesShowTheirText(in: window.threadCard.timeline)
            }
            outputs += try await Self.renderBoth("design-review-thread", variant: variant, scale: scale, in: scene, into: folder)
            _ = try DesignAudits.write(outputs, surface: "a11y-text-\(variant)", context: .other, into: folder)
            return (outputs, window.textLayout.style.textSize.points)
        }

        // Assert
        #expect(run.value.1 == Double(scale.bodyPointSize))
        #expect(run.value.0.count == 4)
        for output in run.value.0 {
            let findings = TextClipCheck.findings(in: output.sidecar)
            #expect(findings.isEmpty, "\(output.sidecar.render): \(findings.joined(separator: "\n"))")
            #expect(output.sidecar.transcriptTextSize == Double(scale.bodyPointSize))
        }
    }

    /// The check fails on each planted mistake in a message row: a label narrower than its one line of text, a label
    /// shorter than its line, two views' runs drawn over each other, a 30 pt avatar and a body that runs past its card;
    /// a truncated label outside the rows and the composer (a header's topic) is not judged.
    @Test func textClipCheckFailsOnPlantedMistakes() throws {
        // Arrange
        let key = try RenderKey(surface: "a11y", state: "planted", appearance: .light)
        let font = "Lato-Regular"
        func run(_ text: String, _ frame: DesignRect, size: Double = 15) -> SidecarTextRun {
            SidecarTextRun(text: text, font: font, size: size, weight: 0, ink: .context, colourRole: nil, frame: frame)
        }
        let views = [
            TextClipCheck.view(0, nil, "NSThemeFrame", nil, DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            TextClipCheck.view(1, 0, "FabricUI.FloatingCardView", .card, DesignRect(x: 400, y: 40, width: 1000, height: 856)),
            TextClipCheck.view(6, 1, "FabricUI.TimelineRowView", nil, DesignRect(x: 400, y: 50, width: 1000, height: 300)),
            TextClipCheck.view(2, 6, "NSTextField", nil, DesignRect(x: 420, y: 60, width: 40, height: 20), text: run("Design Review", DesignRect(x: 420, y: 60, width: 40, height: 20))),
            TextClipCheck.view(3, 6, "NSTextField", nil, DesignRect(x: 420, y: 100, width: 200, height: 8), text: run("Short", DesignRect(x: 420, y: 100, width: 200, height: 8))),
            TextClipCheck.view(4, 6, "NSTextField", nil, DesignRect(x: 420, y: 140, width: 200, height: 20), text: run("Over", DesignRect(x: 420, y: 140, width: 200, height: 20))),
            TextClipCheck.view(5, 6, "NSTextField", nil, DesignRect(x: 500, y: 145, width: 200, height: 20), text: run("Under", DesignRect(x: 500, y: 145, width: 200, height: 20))),
            TextClipCheck.view(7, 6, "FabricUI.AvatarView", nil, DesignRect(x: 420, y: 204, width: 30, height: 30)),
            TextClipCheck.view(8, 6, "FabricUI.MessageTextView", nil, DesignRect(x: 470, y: 220, width: 1100, height: 20)),
            TextClipCheck.view(9, 1, "NSTextField", nil, DesignRect(x: 420, y: 400, width: 40, height: 20), text: run("A header's topic", DesignRect(x: 420, y: 400, width: 40, height: 20))),
        ]
        let sidecar = RenderSidecar(render: key, set: .e, scale: 2, displayOptions: .standard, transcriptTextSize: 30, media: .ready, views: views, menus: [])

        // Act
        let findings = TextClipCheck.findings(in: sidecar)

        // Assert
        #expect(findings.contains { $0.hasPrefix("cut short") && $0.contains("Design Review") }, "\(findings)")
        #expect(findings.contains { $0.hasPrefix("shorter than its line") && $0.contains("Short") }, "\(findings)")
        #expect(findings.contains { $0.hasPrefix("overlaps") && $0.contains("Over") }, "\(findings)")
        #expect(findings.contains { $0.hasPrefix("avatar") }, "\(findings)")
        #expect(findings.contains { $0.hasPrefix("body runs past its card") }, "\(findings)")
        #expect(!findings.contains { $0.contains("A header's topic") }, "a label outside the rows and the composer is not judged: \(findings)")
    }

    /// Renders the window as `state` at `variant` in light and dark.
    static func renderBoth(
        _ state: String, variant: String, scale: TranscriptScale, in scene: DesignScene, into folder: RenderRunFolder
    ) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "s32", state: state, appearance: appearance, variant: variant)
            outputs.append(
                try await scene.render(RenderRequest(key: key, set: .e, transcriptTextSize: Double(scale.bodyPointSize)), into: folder))
        }
        return outputs
    }
}

/// Reads a render's sidecar for text the window clips at a text step (2.2, 3.32.7), in the cards, where the step
/// applies: a run whose frame is narrower than its one line of text (cut short) or shorter than that line, runs of two
/// views drawn over each other, a message row's avatar that is not 36 pt, and a message body that runs past its card.
@MainActor
enum TextClipCheck {
    /// The tolerance of every comparison, in points.
    static let slack: Double = 1

    /// Where a view's words are: a message's text view reaches `TimelineRowMetrics.runBottom` above its first line and
    /// below its last (`TimelineRowView`), so a code box that starts or ends the message keeps its edge in the row's
    /// space; the run frame the sidecar records is that whole view.
    static func textFrame(of view: SidecarView, run: DesignRect) -> DesignRect {
        guard view.className.hasSuffix(".MessageTextView") else {
            return run
        }
        let overhang = Double(TimelineRowMetrics.runBottom)
        return DesignRect(x: run.x, y: run.y + overhang, width: run.width, height: max(0, run.height - 2 * overhang))
    }

    /// What `sidecar` clips. The step scales the message rows and the composer (2.1's "× s" roles), so the checks read
    /// those: a card header, which keeps its size and truncates a long topic by design, and a pill floating over the
    /// transcript are not judged.
    static func findings(in sidecar: RenderSidecar) -> [String] {
        let scaled = sidecar.views.filter { view in
            view.visibility == .shown && (row(of: view, in: sidecar) != nil || ([view] + sidecar.ancestors(of: view)).contains { $0.part == .composer })
        }
        var findings: [String] = []
        var placed: [(view: SidecarView, frame: DesignRect, text: String, group: Int)] = []
        for view in scaled where !view.textRuns.isEmpty {
            let texts = view.textRuns.map(\.text).joined()
            guard let first = view.textRuns.first, !texts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            placed.append((view, textFrame(of: view, run: first.frame), texts, row(of: view, in: sidecar) ?? -1))
            guard ["NSTextField", "NSButton"].contains(where: { view.className.hasSuffix($0) }) || view.className.hasSuffix("Label") else {
                continue
            }
            let line = lineHeight(of: first)
            if first.frame.height + slack < line {
                findings.append("shorter than its line: \(view.className) \(texts.debugDescription) \(first.frame.height) < \(line)")
            }
            let oneLine = first.frame.height < line * 1.8
            let width = view.textRuns.reduce(0) { $0 + textWidth(of: $1) }
            if oneLine, width > first.frame.width + slack {
                findings.append("cut short: \(view.className) \(texts.debugDescription) \(width) > \(first.frame.width)")
            }
        }
        for (index, one) in placed.enumerated() {
            for other in placed[(index + 1)...] where one.group == other.group && !related(one.view, other.view, in: sidecar) {
                let (width, height) = overlap(one.frame, other.frame)
                if width > 2, height > max(3, min(one.frame.height, other.frame.height) / 4) {
                    findings.append("overlaps: \(one.text.debugDescription) and \(other.text.debugDescription) by \(width) x \(height) pt")
                }
            }
        }
        for view in scaled where view.className.hasSuffix("AvatarView") {
            guard let parent = view.parent.flatMap(sidecar.view), parent.className.hasSuffix("TimelineRowView") else {
                continue
            }
            if abs(view.frame.width - 36) > slack / 2 {
                findings.append("avatar \(view.frame.width) pt wide in a message row")
            }
        }
        for view in scaled where view.className.hasSuffix("MessageTextView") {
            guard let card = ([view] + sidecar.ancestors(of: view)).first(where: { $0.region == .card }) else {
                continue
            }
            if view.frame.x + view.frame.width > card.frame.x + card.frame.width + slack {
                findings.append("body runs past its card: \(view.frame.x + view.frame.width) > \(card.frame.x + card.frame.width)")
            }
        }
        return findings
    }

    /// The message row `view` sits in (its nearest `TimelineRowView`), if any.
    static func row(of view: SidecarView, in sidecar: RenderSidecar) -> Int? {
        ([view] + sidecar.ancestors(of: view)).first { $0.className.hasSuffix("TimelineRowView") }?.id
    }

    /// Whether one view holds the other, so their runs share space by design.
    static func related(_ one: SidecarView, _ other: SidecarView, in sidecar: RenderSidecar) -> Bool {
        one.id == other.id || sidecar.ancestors(of: one).contains { $0.id == other.id } || sidecar.ancestors(of: other).contains { $0.id == one.id }
    }

    /// How far two frames share space across and down.
    static func overlap(_ one: DesignRect, _ other: DesignRect) -> (width: Double, height: Double) {
        let width = min(one.x + one.width, other.x + other.width) - max(one.x, other.x)
        let height = min(one.y + one.height, other.y + other.height) - max(one.y, other.y)
        return width > 0 && height > 0 ? (width, height) : (0, 0)
    }

    /// The font a run is drawn in.
    static func font(of run: SidecarTextRun) -> NSFont {
        NSFont(name: run.font, size: run.size) ?? NSFont.systemFont(ofSize: run.size)
    }

    /// The height one line of `run` takes: its font's ascent and descent.
    static func lineHeight(of run: SidecarTextRun) -> Double {
        let font = font(of: run)
        return Double((font.ascender - font.descender).rounded(.down))
    }

    /// The width `run`'s text takes on one line.
    static func textWidth(of run: SidecarTextRun) -> Double {
        Double((run.text as NSString).size(withAttributes: [.font: font(of: run)]).width)
    }

    /// One view record for a planted sidecar.
    static func view(
        _ id: Int, _ parent: Int?, _ className: String, _ region: DesignRegion?, _ frame: DesignRect, text: SidecarTextRun? = nil
    ) -> SidecarView {
        SidecarView(
            id: id, parent: parent, className: className, origin: .system(framework: "AppKit"), identifier: nil, region: region, frame: frame,
            visibility: .shown, alpha: 1, glass: .notGlass, colours: [], textRuns: text.map { [$0] } ?? [], symbols: [], accessibility: nil,
            nextKeyView: nil, bubble: nil)
    }
}
