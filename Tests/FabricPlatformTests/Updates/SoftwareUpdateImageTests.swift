@testable import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct SoftwareUpdateImageTests {
    @Test func readOnlyDiskImageStagesOnTheInstallVolumeAndDetaches() async throws {
        let fixture = try ExchangeFixture()
        let source = try TestScratch.newFolder(named: "image-source")
        let inImage = source.appending(path: "Fabric.app")
        try ExchangeFixture.write(fixture.new, at: inImage)
        let image = try await image(of: source)
        let bytes = try Data(contentsOf: image)
        let candidate = try ReleaseFixture.select(ReleaseFixture.response(assets: [ReleaseFixture.asset(bytes: bytes)]))
        let offer = try #require(candidate.offer)
        let stager = UpdateStaging(installation: fixture.installation, images: UpdateDiskImages(), validator: fixture.validator)
        let stage = try await stager.stage(offer, image: image)
        #expect(try fixture.validator.validate(fixture.installation.stagedApp(stage)) == fixture.new)
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.old)
        let stageNode = try UpdateNode(directory: fixture.installation.stageDirectory(stage))
        let targetNode = try UpdateNode(directory: fixture.installation.target)
        #expect(stageNode.device == targetNode.device)
        let downloads = try FileManager.default.contentsOfDirectory(atPath: image.deletingLastPathComponent().path)
        #expect(downloads == [image.lastPathComponent])
    }

    @Test func badDiskImageDoesNotTouchInstalledApp() async throws {
        let fixture = try ExchangeFixture()
        let work = try TestScratch.newFolder(named: "image")
        let image = work.appending(path: "fixture.dmg")
        try ReleaseFixture.bytes.write(to: image)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path)
        let stager = UpdateStaging(installation: fixture.installation, images: UpdateDiskImages(), validator: fixture.validator)
        await #expect(throws: UpdateProblem.invalidDownload) { try await stager.stage(fixture.offer, image: image) }
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path) == [image.lastPathComponent])
    }

    private func image(of source: URL) async throws -> URL {
        let folder = try TestScratch.newFolder(named: "download")
        let image = folder.appending(path: "fixture.dmg")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hdiutil")
        process.arguments = ["create", "-srcfolder", source.path, "-format", "UDZO", "-fs", "HFS+", "-quiet", image.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
        try #require(status == 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path)
        return image
    }
}
