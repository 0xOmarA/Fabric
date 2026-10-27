import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Renders of today's main window over the design corpus, with their sidecars, the audits of DESIGN.md 5.5 and the
/// critic packet of the window surface (DESIGN.md 5.3 to 5.6): the run `scripts/design-renders.sh` makes for W14.2,
/// which proves the harness end to end before any wave 14 surface exists, and the baseline the later packages'
/// renders are compared with. The window predates the redesign, so its audits report findings; the test checks that
/// every render, sidecar, audit report and packet is written and that the packet names the mapped captures in place.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TodaysWindowRenders {
    /// Each corpus conversation of today's window renders in dark and light at 1100 × 720 (set A) and at the three
    /// window sizes of set B, each PNG with its sidecar, the audits of every render are written, and the critic packet
    /// of the window surface lists every render and the window's mapped captures (09 first) by their own paths.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func todaysWindowRendersTheCorpusConversationsWithAuditsAndPacket() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "todays-window-run")
        let rows: [CorpusRow] = [.aliceDirect, .bobDirect, .designReview, .weekendClimbing, .community, .invites]
        let conversations: [(CorpusRoom, String)] = [
            (.aliceDirect, "alice-direct"), (.bobDirect, "bob-direct"), (.designReview, "design-review"), (.weekendClimbing, "weekend-climbing"),
            (.community, "fabric-community"),
        ]

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await scene.seedCorpus(rows)
            try await scene.waitForCorpus(manifest, rows: rows, timeout: .seconds(600)) { expectation in
                switch expectation {
                case .verified, .verifiedThenChanged, .producible: false
                default: true
                }
            }
            var outputs: [RenderOutput] = []
            for appearance in DesignAppearance.allCases {
                outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: "no-selection", appearance: appearance)), into: folder))
            }
            for (role, state) in conversations {
                let room = try #require(manifest.rooms[role])
                session.show(room, anchor: .liveEnd, thread: .main)
                try await scene.settleFrames()
                for appearance in DesignAppearance.allCases {
                    outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: state, appearance: appearance)), into: folder))
                }
                if role == .designReview {
                    for size in RenderSet.b.sizes where size != .standard {
                        for appearance in RenderSet.b.appearances {
                            outputs.append(
                                try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: state, appearance: appearance, size: size), set: .b), into: folder))
                        }
                    }
                }
            }
            let findings = try DesignAudits.write(outputs, surface: "s3", context: .other, into: folder)
            let packet = try CriticPacketBuilder.build(
                CriticPacketRequest(
                    surface: "s3", subjects: ["s3", "s4", "s7", "s8"], specSections: ["DESIGN.md 3.3", "DESIGN.md 3.4", "DESIGN.md 3.7", "DESIGN.md 3.8"],
                    run: folder, references: ReferenceLibrary.open(ReferenceLibrary.defaultRoot(repository: DesignRepository.root, environment: ProcessInfo.processInfo.environment)),
                    repository: DesignRepository.root, findings: findings))
            return TodaysWindowRun(outputs: outputs, packet: packet)
        }

        // Assert
        let outputs = run.value.outputs
        #expect(outputs.count == 2 + conversations.count * 2 + 4)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) && FileManager.default.fileExists(atPath: $0.sidecarURL.path) })
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "audits/s3.json").path))
        #expect(Set(run.value.packet.renders.map(\.png.lastPathComponent)).isSuperset(of: outputs.map(\.png.lastPathComponent)))
        #expect(run.value.packet.captures.first?.id == "09")
        #expect(run.value.packet.capturePaths.allSatisfy { !DesignPaths.isInside($0, folder.url) })
    }
}

/// What the run of today's window produced.
struct TodaysWindowRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The window surface's critic packet.
    let packet: CriticPacket
}

/// Runs the audits of DESIGN.md 5.5 that read a render's sidecar and pixels over a surface's renders and writes their
/// findings to `<run>/audits/<surface>.json`, where the critic packet and the surface packages read them.
@MainActor
enum DesignAudits {
    /// The findings of every render in `outputs`, written for `surface`.
    static func write(_ outputs: [RenderOutput], surface: String, context: FeatureContext, into run: RenderRunFolder) throws -> [DesignFinding] {
        var findings: [DesignFinding] = []
        for output in outputs {
            findings += GlassAudit.findings(in: output.sidecar)
            findings += CustomViewAudit.findings(in: output.sidecar, catalog: .designSystem)
            findings += FeatureAudit.findings(in: output.sidecar, context: context, traces: .notChecked)
            findings += SymbolAudit.findings(in: output.sidecar)
            findings += KeyViewLoopAudit.findings(in: output.sidecar)
            findings += ContrastSampler.findings(in: output.sidecar, pixels: output.pixels)
        }
        let folder = run.url.appending(path: "audits", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(DesignJSON.array(findings).encoded()).write(to: folder.appending(path: "\(surface).json"), options: .atomic)
        return findings
    }
}
