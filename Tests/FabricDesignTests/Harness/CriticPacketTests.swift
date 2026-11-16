import AppKit
import CryptoKit
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The critic packet of DESIGN.md 5.6 (revision 3): it names the Slack captures the reference mapping gives a surface
/// where they are, never copies one, and refuses a reference library inside the repository's tracked tree or the run.
@MainActor
@Suite(.scratchDirectory)
struct CriticPacketTests {
    /// A packet for the window surface lists its renders and the mapped captures in the mapping's order (light first,
    /// then dark, then structure only), each with its mode, and the never-imitated ones, by their paths in the library;
    /// no file the packet builder wrote, and no file anywhere in the render run, holds a capture's bytes; a library inside
    /// the tracked tree (`docs/`) and one inside the render run are refused before anything is written.
    @Test func criticPacketNeverIncludesReferencesInTheRepository() throws {
        // Arrange
        let library = try TestScratch.newFolder(named: "design-refs-slack")
        let mapped = ReferenceMapping.captures(for: "s3").map(\.id)
        let captures = try Self.standInCaptures(in: library, names: mapped + ["shell/005"])
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let window = FixtureWindows.make()
        _ = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "s3", state: "no-selection", appearance: .dark)), into: run)
        let repository = DesignRepository.root
        let request = CriticPacketRequest(
            surface: "s3", subjects: ["s3"], specSections: ["DESIGN.md 3.3"], run: run, references: ReferenceLibrary.open(library), repository: repository,
            findings: [])
        let tracked = repository.appending(path: "docs/design", directoryHint: .isDirectory)
        let inside = CriticPacketRequest(
            surface: "s3", subjects: ["s3"], specSections: [], run: run, references: ReferenceLibrary.open(tracked), repository: repository, findings: [])
        let inRun = CriticPacketRequest(
            surface: "s3", subjects: ["s3"], specSections: [], run: run, references: ReferenceLibrary.open(run.url), repository: repository, findings: [])

        // Act
        let packet = try CriticPacketBuilder.build(request)
        let refused = Result { () throws(CriticPacketFailure) in try CriticPacketBuilder.build(inside) }
        let refusedInRun = Result { () throws(CriticPacketFailure) in try CriticPacketBuilder.build(inRun) }

        // Assert
        #expect(packet.captures.map(\.id) == mapped)
        #expect(packet.captures.first.map { [$0.id, $0.mode.rawValue] } == ["messages/004", "light"])
        #expect(packet.captures.contains { $0.id == "dark-extra/011" && $0.mode == .dark })
        #expect(packet.captures.contains { $0.id == "shell/043" && $0.mode == .structureOnly })
        #expect(packet.capturePaths.allSatisfy { DesignPaths.isInside($0, library) })
        #expect(packet.neverImitated.contains { $0.id == "shell/005" && $0.location != .unavailable })
        let written = try Self.files(under: run.url)
        let captureHashes = Set(captures.values)
        #expect(try written.allSatisfy { !captureHashes.contains(try Self.digest(of: $0)) })
        #expect(written.contains { $0.lastPathComponent == "packet.json" })
        let document = try JSONDocument.parse(Array(try Data(contentsOf: run.url.appending(path: "critic/s3/packet.json")))).root
        #expect(
            try document.member("captures").elements().first?.decode(String.self, at: "path")
                == library.appending(path: "messages/004-stand-in.png").path)
        #expect(refused == .failure(.referencesInsideRepository(tracked.path)))
        #expect(refusedInRun == .failure(.referencesInsideRenderRun(run.url.path)))
    }

    /// A run folder that several suites share holds their Slack comparison pictures beside a surface's renders: the
    /// packet lists the renders alone and is built, where a comparison picture, which has no sidecar, would otherwise
    /// fail it as an unreadable sidecar.
    @Test func criticPacketSkipsComparisonPicturesInASharedRun() throws {
        // Arrange
        let library = try TestScratch.newFolder(named: "design-refs-slack")
        _ = try Self.standInCaptures(in: library, names: ReferenceMapping.captures(for: "s3").map(\.id))
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let window = FixtureWindows.make()
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "s3", state: "no-selection", appearance: .dark)), into: run)
        let surface = output.png.deletingLastPathComponent()
        for name in ["row-19-notifications-line.dark.side-by-side.png", "owner-01-dm-messages.side-by-side.png", "slack-039-about.reference.png"] {
            try FileManager.default.copyItem(at: output.png, to: surface.appending(path: name))
        }
        let request = CriticPacketRequest(
            surface: "s3", subjects: ["s3"], specSections: ["DESIGN.md 3.3"], run: run, references: ReferenceLibrary.open(library),
            repository: DesignRepository.root, findings: [])

        // Act
        let packet = Result { () throws(CriticPacketFailure) in try CriticPacketBuilder.build(request) }

        // Assert
        #expect(try packet.get().renders.map(\.png.lastPathComponent) == [output.png.lastPathComponent])
    }

    /// Stand-in captures, one per `area/NNN` name, at `library/<area>/<NNN>-stand-in.png`, each with bytes no other file
    /// has; returns each name's SHA-256.
    static func standInCaptures(in library: URL, names: [String]) throws -> [String: String] {
        var digests: [String: String] = [:]
        for name in names {
            let parts = name.split(separator: "/").map(String.init)
            let folder = library.appending(path: parts[0], directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "\(parts[1])-stand-in.png")
            try Data("stand-in capture \(name) \(UUID().uuidString)".utf8).write(to: file)
            digests[name] = try digest(of: file)
        }
        return digests
    }

    /// Every regular file under `folder`.
    static func files(under folder: URL) throws -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        return try walker.compactMap { $0 as? URL }.filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
    }

    /// The SHA-256 of a file, in hex.
    static func digest(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file)).map { String($0, radix: 16) }.joined()
    }
}

/// The repository the tests run in: `FABRIC_REPO_ROOT` when the runner sets it, else three folders above this file.
enum DesignRepository {
    /// The repository root.
    static var root: URL {
        if let named = ProcessInfo.processInfo.environment["FABRIC_REPO_ROOT"], !named.isEmpty {
            return URL(filePath: named, directoryHint: .isDirectory)
        }
        return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}
