import FabricAPI
@testable import FabricAccount
import FabricCore
import Foundation
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// A network failure reaches a log line as its case and status (requirement 8, "Logging"; backbone 7.2): what the server
/// wrote, a page it named and the identifiers it sent never appear in clear in the unified log or an export.
struct RegistrationProbeLogTests {
    /// The registration probe's refusals, each carrying a planted server value (a backup version, an error code the
    /// server made up), log their case and status; the public text holds none of the planted values.
    @Test func refusedProbeLogsCaseAndStatusAndNoServerValue() async throws {
        // Arrange
        let failures: [NetworkFailure] = [
            .rejected(.wrongRoomKeysVersion(current: try BackupVersionID("planted-backup-8K")), status: 403),
            .rejected(.unrecognizedCode(try ErrorCode("M_PLANTED_CODE_8K")), status: 400),
        ]

        // Act
        let lines = await LogTap.listen { tap in
            for failure in failures {
                #expect(RegistrationProbeAnswer(failure) == .notOffered)
            }
            return tap.records.filter { $0.category == .identity && $0.text.contains("registration probe refused") && $0.text.contains("8K") }
        }

        // Assert
        #expect(lines.count == 2)
        #expect(lines.map(\.publicText).contains("registration probe refused: wrongRoomKeysVersion(current: <mask.hash>) with status 403"))
        #expect(lines.allSatisfy { !$0.publicText.contains("planted") && !$0.publicText.contains("8K") }, "\(lines.map(\.publicText))")
    }
}
#endif
