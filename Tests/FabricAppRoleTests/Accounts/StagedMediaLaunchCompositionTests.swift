import FabricAccount
import FabricAppRole
import FabricCore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The composed app's owner runs the staged-media sweep (DC 12.5): what a process killed in the middle of a send left in
/// the account's staging folder is gone once the owner's first import pass ran at launch.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StagedMediaLaunchCompositionTests {
    /// A staged file a pass had seen referred to whose send then ended (the mark on its date) and an hour-old staged file
    /// nothing ever recorded are deleted after launch; a history bundle's file, which the sweep never judges, stays.
    @Test func launchDeletesTheStagedFilesAKilledProcessLeft() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let staging = scene.paths.account(account.key).staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let released = String(repeating: "a1", count: 16)
        let unclaimed = String(repeating: "b2", count: 16)
        let bundle = "history-bundle-kept.bin"
        let dates = [released: StagedMediaSweep.releasedMark, unclaimed: Date(timeIntervalSince1970: 1_000_000), bundle: Date(timeIntervalSince1970: 1_000_000)]
        for (name, date) in dates {
            let url = staging.appending(path: name, directoryHint: .notDirectory)
            try Data("ciphertext".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
        }
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        await scene.settle { Self.names(in: staging) == [bundle] }
        let left = Self.names(in: staging)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(left == [bundle])
    }

    /// The files in `staging`, sorted, without the spill folder.
    static func names(in staging: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: staging.path(percentEncoded: false))) ?? []).filter { $0 != "spill" }.sorted()
    }
}
