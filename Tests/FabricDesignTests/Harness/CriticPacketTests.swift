import AppKit
import CryptoKit
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The critic packet of DESIGN.md 5.6: it names the captures the reference mapping gives a surface where they are,
/// never copies one, and refuses a reference library inside the repository's tracked tree.
@MainActor
@Suite(.scratchDirectory)
struct CriticPacketTests {
    /// A packet for the window surface lists its renders and the mapped captures (09 first) and the never-imitated
    /// ones by their paths in the library; no file the packet builder wrote, and no file anywhere in the render run,
    /// holds a capture's bytes; and a library inside the tracked tree (`docs/`) is refused before anything is written.
    @Test func criticPacketNeverIncludesOwnerCapturesInTheRepository() throws {
        // Arrange
        let library = try TestScratch.newFolder(named: "design-refs")
        let captures = try Self.standInCaptures(in: library, numbers: ["09", "10a", "08", "12", "33", "22", "44"])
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

        // Act
        let packet = try CriticPacketBuilder.build(request)
        let refused = Result { () throws(CriticPacketFailure) in try CriticPacketBuilder.build(inside) }

        // Assert
        #expect(packet.captures.map(\.id) == ["09", "10a", "08", "12", "33"])
        #expect(packet.capturePaths.allSatisfy { DesignPaths.isInside($0, library) })
        #expect(Set(packet.capturePaths.map(\.lastPathComponent)) == Set(captures.keys.map { "\($0)-stand-in.png" }))
        let written = try Self.files(under: run.url)
        let captureHashes = Set(captures.values)
        #expect(try written.allSatisfy { !captureHashes.contains(try Self.digest(of: $0)) })
        #expect(written.contains { $0.lastPathComponent == "packet.json" })
        let document = try JSONDocument.parse(Array(try Data(contentsOf: run.url.appending(path: "critic/s3/packet.json")))).root
        #expect(try document.member("captures").elements().first?.decode(String.self, at: "path") == library.appending(path: "dark/09-stand-in.png").path)
        #expect(refused == .failure(.referencesInsideRepository(tracked.path)))
    }

    /// Stand-in captures under `library/dark/`, one per number, each with bytes no other file has; returns each
    /// number's SHA-256.
    static func standInCaptures(in library: URL, numbers: [String]) throws -> [String: String] {
        let dark = library.appending(path: "dark", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dark, withIntermediateDirectories: true)
        var digests: [String: String] = [:]
        for number in numbers {
            let file = dark.appending(path: "\(number)-stand-in.png")
            try Data("stand-in capture \(number) \(UUID().uuidString)".utf8).write(to: file)
            digests[number] = try digest(of: file)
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
