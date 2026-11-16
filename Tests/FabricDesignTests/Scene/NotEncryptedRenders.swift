import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The two cases of 3.8.3's "Not encrypted" mark rendered in Design Review, an encrypted conversation, in light and
/// dark: Priya's message sent in clear (`sentinclear-message`) and her edit in clear of her encrypted message, which
/// shows as its own row while the original keeps its text (`sentinclear-ignorededit`). Each render draws the red mark on
/// the clear rows and nowhere else.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NotEncryptedRenders {
    /// The words of Priya's clear message.
    static let clearText = "Pushing the copy deck without the app, it's quicker"
    /// The words of her encrypted message, which her clear edit tries to replace.
    static let secretText = "The launch date stays between us"

    /// Both states, each in light and dark: two marked rows (the clear message and the ignored edit), every render
    /// written with its sidecar.
    @Test func notEncryptedRowsRenderWithTheRedMark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "not-encrypted")

        // Act
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: [.designReview(.conversation)])) { scene, corpus in
            let session = corpus.session
            let room = try corpus.room(.designReview)
            let priya = try await corpus.peer(.priya)
            _ = try await priya.sync()
            let account = try #require(corpus.accounts[.priya])
            let secret = try await priya.send(text: Self.secretText, in: room)
            _ = try await corpus.rawSend(as: account, in: room, type: "m.room.message", content: ["msgtype": "m.text", "body": .string(Self.clearText)])
            _ = try await corpus.rawSend(
                as: account, in: room, type: "m.room.message",
                content: [
                    "msgtype": "m.text", "body": "* The launch date is public now",
                    "m.new_content": ["msgtype": "m.text", "body": "The launch date is public now"],
                    "m.relates_to": ["rel_type": "m.replace", "event_id": .string(secret.rawValue)],
                ])
            await scene.show(room, at: .liveEnd, in: session)
            let window = try #require(scene.window)
            try await scene.settle("the clear message and the clear edit marked") { Self.markedRows(in: window) == 2 }
            var outputs: [RenderOutput] = []
            var marked: [Int] = []
            for state in ["sentinclear-message", "sentinclear-ignorededit"] {
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s8", state: state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                    marked.append(Self.markedRows(in: try #require(scene.window)))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s8-not-encrypted", context: .other, into: folder)
            let lines = RenderedTranscript.rowLines(in: window)
            return NotEncryptedRun(outputs: outputs, marked: marked, lines: lines)
        }

        // Assert
        #expect(run.value.outputs.count == 2 * RenderSet.a.appearances.count)
        #expect(run.value.marked.allSatisfy { $0 == 2 }, "\(run.value.marked)")
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        let shown = run.value.lines.joined(separator: "\n")
        #expect(shown.contains("Not encrypted"), "\(shown)")
    }

    /// How many shown timeline rows of `window` draw the "Not encrypted" mark.
    static func markedRows(in window: NSWindow) -> Int {
        var count = 0
        var pending: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = pending.popLast() {
            if let row = view as? TimelineRowView, !row.isHiddenOrHasHiddenAncestor,
                row.drawnMarks.contains(where: { if case .symbol(.shieldSlash, _, _, .failure) = $0.shape { true } else { false } })
            {
                count += 1
            }
            pending += view.subviews
        }
        return count
    }
}

/// What the run produced.
struct NotEncryptedRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// How many rows drew the mark in each render.
    let marked: [Int]
    /// The transcript's row lines at the end.
    let lines: [String]
}
