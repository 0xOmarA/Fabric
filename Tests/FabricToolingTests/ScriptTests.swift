import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct TestRunnerScriptTests {
    @Test(arguments: ["platform", "keychain", "gui"])
    func optInSuitesRequireAnExplicitRequest(_ suite: String) async throws {
        let result = try await Tooling.run(Tooling.script("test.sh"), arguments: [suite])
        #expect(result.status != 0)
        #expect(result.standardError.contains("--opt-in"))
    }
}

/// `scripts/fetch-webrtc.sh`: the archive is installed only when its SHA-256 matches.
@Suite(.scratchDirectory)
struct FetchWebRTCScriptTests {
    /// A scratch folder holding a one-file archive that stands in for the XCFramework zip.
    private struct FakeArchive {
        /// Scratch folder removed by the caller.
        let scratch: URL
        /// `file://` URL of the archive.
        let url: String
        /// SHA-256 of the archive bytes.
        let sha256: String
        /// Folder the script is told to install into.
        let destination: URL
    }

    /// Zips a one-file framework folder and records the archive digest, so the script can be pointed at it.
    private func makeArchive() async throws -> FakeArchive {
        let scratch = try Tooling.makeScratchDirectory()
        let payload = scratch.appending(path: "payload/WebRTC.xcframework", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try "fake framework".write(to: payload.appending(path: "Info.plist"), atomically: true, encoding: .utf8)
        let archive = scratch.appending(path: "WebRTC.xcframework.zip")
        let zip = try await Tooling.run(
            URL(filePath: "/usr/bin/zip"), arguments: ["-q", "-r", archive.path(), "WebRTC.xcframework"],
            currentDirectory: scratch.appending(path: "payload"))
        #expect(zip.status == 0)
        let digest = try await Tooling.run(URL(filePath: "/usr/bin/shasum"), arguments: ["-a", "256", archive.path()])
        let sha256 = String(digest.standardOutput.prefix(64))
        return FakeArchive(
            scratch: scratch, url: archive.absoluteString, sha256: sha256,
            destination: scratch.appending(path: "vendor", directoryHint: .isDirectory))
    }

    /// The environment that points the script at the fake archive and the scratch destination.
    private func environment(for archive: FakeArchive, sha256: String) -> [String: String] {
        [
            "FABRIC_WEBRTC_URL": archive.url,
            "FABRIC_WEBRTC_SHA256": sha256,
            "FABRIC_WEBRTC_DEST": archive.destination.path(),
        ]
    }

    /// A tampered or truncated archive is never unpacked: the digest check runs before anything lands in the
    /// destination.
    @Test func fetchFailsAndInstallsNothingWhenTheHashDoesNotMatch() async throws {
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }
        let wrong = String(repeating: "0", count: 64)

        let result = try await Tooling.run(
            Tooling.script("fetch-webrtc.sh"), environment: environment(for: archive, sha256: wrong))

        #expect(result.status == 1)
        #expect(result.standardError.contains("SHA-256 mismatch: expected \(wrong), got \(archive.sha256)"))
        #expect(
            !FileManager.default.fileExists(atPath: archive.destination.appending(path: "WebRTC.xcframework").path()))
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.destination.path()).isEmpty)
    }

    /// The happy path installs the unpacked framework into the destination folder.
    @Test func fetchInstallsTheFrameworkWhenTheHashMatches() async throws {
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }

        let result = try await Tooling.run(
            Tooling.script("fetch-webrtc.sh"), environment: environment(for: archive, sha256: archive.sha256))
        let installed = try String(
            contentsOf: archive.destination.appending(path: "WebRTC.xcframework/Info.plist"), encoding: .utf8)

        #expect(result.status == 0)
        #expect(installed == "fake framework")
    }

    /// An installed framework makes the script a silent no-op, with no download and no digest check.
    @Test func fetchDoesNothingWhenTheFrameworkIsAlreadyPresent() async throws {
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }
        let present = archive.destination.appending(path: "WebRTC.xcframework", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)
        let wrong = String(repeating: "0", count: 64)

        let result = try await Tooling.run(
            Tooling.script("fetch-webrtc.sh"), environment: environment(for: archive, sha256: wrong))

        #expect(result.status == 0)
        #expect(result.standardError.isEmpty)
    }

    /// A failed download exits non-zero and leaves the destination without a framework.
    @Test func fetchFailsWhenTheArchiveCannotBeDownloaded() async throws {
        let archive = try await makeArchive()
        defer { try? FileManager.default.removeItem(at: archive.scratch) }
        var settings = environment(for: archive, sha256: archive.sha256)
        settings["FABRIC_WEBRTC_URL"] = "file:///nonexistent/WebRTC.zip"

        let result = try await Tooling.run(Tooling.script("fetch-webrtc.sh"), environment: settings)

        #expect(result.status != 0)
        #expect(
            !FileManager.default.fileExists(atPath: archive.destination.appending(path: "WebRTC.xcframework").path()))
    }

    /// Pins the digest and archive name of the published M154 build, so changing either is a deliberate edit.
    @Test func checkedInScriptPinsThePublishedDigestOfTheM154Archive() throws {
        let script = try String(contentsOf: Tooling.script("fetch-webrtc.sh"), encoding: .utf8)

        let pinned = script.contains("a2bcdda93578c82452ceb6e49d54a2746e1bcb4caf7c2fa601ffac8028b58c16")

        #expect(pinned)
        #expect(script.contains("WebRTC-M154.xcframework.zip"))
    }
}
