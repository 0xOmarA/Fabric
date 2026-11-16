import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// The launch path's custody line (backbone 7.2, 7.3): opening an account's surface logs the custody verdict by its case
/// name alone, as the custody check's own line does. The verdict's payload holds the store's ID and its key check, which
/// `String(describing:)` printed in clear as decimal byte arrays into every launch's log.
@MainActor
@Suite(.scratchDirectory)
struct LaunchCustodyLogTests {
    /// A signed-in account's surface opens with its store usable, and the launch line reads `usable` and nothing more:
    /// none of the store ID's or the key check's bytes, in the line's full text or in what the unified log shows in clear.
    @Test func launchCustodyLineNamesTheVerdictAndNoneOfItsBytes() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let process = try await AppProcess.open(scene.system)
        let row = try #require(await process.listedAccounts().accounts?.first { $0.key == account.key })
        let own = CrashScope(world: try TestScratch.newFolder(named: "custody-lines"))

        // Act
        let lines = await LogTap.listen { tap in
            let opening = await CrashPoints.withScope(own) { await AccountSurface.open(row, process: process) }
            if case .unavailable = opening {
                Issue.record("the surface did not open")
            }
            return tap.records.filter { $0.origin == .crashWorld(own.world) && $0.category == .launch && $0.text.hasPrefix("launch custody check:") }
        }

        // Assert
        #expect(lines.map(\.text).contains("launch custody check: usable"))
        #expect(lines.allSatisfy { $0.text == $0.publicText }, "the custody line hides nothing, so it must hold nothing secret")
        #expect(lines.allSatisfy { !$0.text.contains("storeID") && !$0.text.contains("keyCheck") }, "lines: \(lines.map(\.text))")
        #expect(lines.allSatisfy { LogExportByteArrays.count(in: $0.publicText) == 0 })
    }
}

/// Counts printed byte arrays, the shape `String(describing:)` gives a `[UInt8]` field: 16 or more numbers of at most
/// three digits separated by commas.
enum LogExportByteArrays {
    /// The number of printed byte arrays in `text`.
    static func count(in text: String) -> Int {
        text.matches(of: #/[0-9]{1,3}(?:, *[0-9]{1,3}){15,}/#).count
    }
}
#endif
