import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The production main window over the design corpus, rendered with its sidecars, every sidecar and pixel audit of
/// DESIGN.md 5.5 and the critic packet of the window surface (5.3 to 5.6): the harness proven end to end on the
/// deterministic scene before the redrawn shell exists. The window predates revision 3, so its audits report findings;
/// the test checks that every render, sidecar, findings file and packet is written and that the packet names the
/// window's mapped Slack captures where they are, never in the run.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MainWindowRenders {
    /// The corpus's conversations (every built row whose room the window shows as a conversation), each with the state
    /// name of its render.
    nonisolated static let conversations: [MainWindowConversation] = [
        MainWindowConversation(row: .aliceDirect, room: .aliceDirect, state: "alice-direct"),
        MainWindowConversation(row: .bobDirect, room: .bobDirect, state: "bob-direct"),
        MainWindowConversation(row: .designReview, room: .designReview, state: "design-review"),
        MainWindowConversation(row: .glassExperiments, room: .glassExperiments, state: "glass-experiments"),
        MainWindowConversation(row: .community, room: .community, state: "community"),
        MainWindowConversation(row: .announcements, room: .announcements, state: "announcements"),
        MainWindowConversation(row: .upgrade, room: .oldProject, state: "old-project"),
    ]

    /// Each corpus conversation (one case each) renders in light and dark at 1440 x 900 (set A) through `DesignScene`,
    /// each PNG beside its sidecar; the audits of its renders are written to `findings/s3-<state>.json`; and the critic
    /// packet lists the renders and, first, the window's mapped captures in the mapping's order, none of them inside the
    /// run (the builder refuses a library in the tracked tree).
    @Test(arguments: MainWindowRenders.conversations)
    func mainWindowRendersTheCorpusWithAuditsAndPacket(_ conversation: MainWindowConversation) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "main-window")
        let references = ReferenceLibrary.open(ReferenceLibrary.defaultRoot(repository: DesignRepository.root, environment: ProcessInfo.processInfo.environment))

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed([conversation.row])
            var outputs: [RenderOutput] = []
            let room = try #require(manifest.rooms[conversation.room])
            session.show(room, anchor: .liveEnd, thread: .main)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: conversation.state, appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let findings = try DesignAudits.write(outputs, surface: "s3-\(conversation.state)", context: .other, into: folder)
            let packet = try CriticPacketBuilder.build(
                CriticPacketRequest(
                    surface: "s3", subjects: ["s3", "s4", "s7", "s8"], specSections: ["DESIGN.md 3.3", "DESIGN.md 3.4", "DESIGN.md 3.7", "DESIGN.md 3.8"],
                    run: folder, references: references, repository: DesignRepository.root, findings: findings))
            return MainWindowRun(outputs: outputs, packet: packet)
        }

        // Assert
        let outputs = run.value.outputs
        #expect(outputs.count == RenderSet.a.appearances.count)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) && FileManager.default.fileExists(atPath: $0.sidecarURL.path) })
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "findings/s3-\(conversation.state).json").path))
        #expect(Set(run.value.packet.renders.map(\.png.lastPathComponent)).isSuperset(of: outputs.map(\.png.lastPathComponent)))
        let window = ReferenceMapping.captures(for: "s3").map(\.id)
        #expect(Array(run.value.packet.captures.map(\.id).prefix(window.count)) == window, "\(run.value.packet.captures.map(\.id))")
        #expect(run.value.packet.capturePaths.allSatisfy { !DesignPaths.isInside($0, folder.url) })
    }
}

/// One conversation of the main window's run.
struct MainWindowConversation: Sendable, CustomTestStringConvertible {
    /// The corpus row that makes it.
    let row: CorpusRow
    /// The corpus room.
    let room: CorpusRoom
    /// The render's state name.
    let state: String

    /// The conversation, for the test report.
    var testDescription: String { "\(row): \(state)" }
}

/// What the main window's run produced.
struct MainWindowRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The window surface's critic packet.
    let packet: CriticPacket
}
