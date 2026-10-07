import FabricCore
import FabricNotify
import FabricRuntime
import Synchronization
import Testing

@testable import FabricUI

/// A suppression store that remembers the reasons it was told about.
final class RecordingSuppression: QuitPromptSuppression, Sendable {
    /// The reasons silenced.
    private let silenced: Mutex<Set<String>>
    /// How often `suppress` was called, with what.
    private let calls = Mutex<[Set<String>]>([])

    /// A store that already silenced `codes`.
    init(silenced: Set<String> = []) {
        self.silenced = Mutex(silenced)
    }

    /// The calls to `suppress`.
    var suppressCalls: [Set<String>] {
        calls.withLock { $0 }
    }

    /// The reasons silenced.
    func suppressedCodes() async -> Set<String> {
        silenced.withLock { $0 }
    }

    /// Remembers `codes`.
    func suppress(_ codes: Set<String>) async {
        calls.withLock { $0.append(codes) }
        silenced.withLock { $0.formUnion(codes) }
    }
}

/// `QuitSheetModel`: when the sheet is asked for, what it names, and what Fix and Quit Anyway do.
@MainActor
struct QuitSheetModelTests {
    /// Three accounts of the scenarios.
    private static let first = QuitConcern(
        account: try! AccountKey("00000000000000000000000000000001"), name: "@ada:example.org",
        state: .onlyWhileOpen(.agentNotRunning(.noLiveAgent)))
    /// An account with another reason.
    private static let second = QuitConcern(
        account: try! AccountKey("00000000000000000000000000000002"), name: "@bob:example.org", state: .degraded(.sessionEnded))
    /// An account sharing the first reason.
    private static let third = QuitConcern(
        account: try! AccountKey("00000000000000000000000000000003"), name: "@cy:example.org",
        state: .onlyWhileOpen(.agentNotRunning(.noLiveAgent)))
    /// An account the user switched off and one that is fine: neither is named.
    private static let quiet = [
        QuitConcern(account: try! AccountKey("00000000000000000000000000000004"), name: "@dee:example.org", state: .off(.backgroundDeliveryOff)),
        QuitConcern(account: try! AccountKey("00000000000000000000000000000005"), name: "@eve:example.org", state: .on),
    ]

    /// Accounts that are fine or switched off by the user never produce a sheet.
    @Test(.timeLimit(.minutes(1))) func fineAndSwitchedOffAccountsProduceNoSheet() async {
        // Arrange
        let suppression = RecordingSuppression()

        // Act
        let sheet = await QuitSheetModel.prepare(concerns: Self.quiet, suppression: suppression)

        // Assert
        #expect(sheet == nil)
    }

    /// Reasons are grouped across accounts and listed most important first.
    @Test(.timeLimit(.minutes(1))) func reasonsAreGroupedAcrossAccountsAndRankedByImportance() async throws {
        // Arrange
        let suppression = RecordingSuppression()

        // Act
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.second, Self.first, Self.third] + Self.quiet, suppression: suppression))

        // Assert
        #expect(
            sheet.state
                == .asking(
                    QuitSheetContent(reasons: [
                        QuitReason(problem: .agentNotRunning(.noLiveAgent), accounts: [Self.first, Self.third], dontAskAgain: false),
                        QuitReason(problem: .sessionEnded, accounts: [Self.second], dontAskAgain: false),
                    ])))
    }

    /// A reason the user silenced is left out, and a sheet of only silenced reasons is not shown.
    @Test(.timeLimit(.minutes(1))) func silencedReasonsAreLeftOut() async throws {
        // Arrange
        let some = RecordingSuppression(silenced: ["agentNotRunning.noLiveAgent"])
        let all = RecordingSuppression(silenced: ["agentNotRunning.noLiveAgent", "sessionEnded"])

        // Act
        let partial = try #require(await QuitSheetModel.prepare(concerns: [Self.first, Self.second], suppression: some))
        let none = await QuitSheetModel.prepare(concerns: [Self.first, Self.second], suppression: all)

        // Assert
        #expect(partial.state == .asking(QuitSheetContent(reasons: [QuitReason(problem: .sessionEnded, accounts: [Self.second], dontAskAgain: false)])))
        #expect(none == nil)
    }

    /// Fix cancels the quit and names the fix of the most important reason.
    @Test(.timeLimit(.minutes(1))) func fixNamesTheFixOfTheMostImportantReason() async throws {
        // Arrange
        let approval = QuitConcern(
            account: try AccountKey("00000000000000000000000000000006"), name: "@fay:example.org",
            state: .onlyWhileOpen(.loginItemNeedsApproval))
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.second, approval], suppression: RecordingSuppression()))

        // Act
        sheet.fix()

        // Assert
        #expect(sheet.state == .decided(.fix(.openLoginItems)))
    }

    /// Quit Anyway remembers exactly the reasons the user ticked, then quits.
    @Test(.timeLimit(.minutes(1))) func quitAnywayRemembersTheTickedReasonsAndQuits() async throws {
        // Arrange
        let suppression = RecordingSuppression()
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.first, Self.second], suppression: suppression))
        sheet.toggleDontAskAgain(code: "sessionEnded")

        // Act
        sheet.quitAnyway()
        let decided = await awaitState(of: sheet) { if case .decided = $0 { true } else { false } }

        // Assert
        #expect(decided == .decided(.quit))
        #expect(suppression.suppressCalls == [["sessionEnded"]])
    }

    /// Ticking a reason twice unticks it, and Quit Anyway with nothing ticked remembers nothing.
    @Test(.timeLimit(.minutes(1))) func tickingTwiceUnticksAndNothingTickedRemembersNothing() async throws {
        // Arrange
        let suppression = RecordingSuppression()
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.first], suppression: suppression))
        sheet.toggleDontAskAgain(code: "agentNotRunning.noLiveAgent")
        sheet.toggleDontAskAgain(code: "agentNotRunning.noLiveAgent")

        // Act
        sheet.quitAnyway()
        _ = await awaitState(of: sheet) { if case .decided = $0 { true } else { false } }

        // Assert
        #expect(suppression.suppressCalls == [[]])
    }
}
