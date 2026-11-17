import FabricCore
import FabricNotify
import FabricPresentation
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
    /// An account with another reason, more important than the first's.
    private static let second = QuitConcern(
        account: try! AccountKey("00000000000000000000000000000002"), name: "@bob:example.org", state: .onlyWhileOpen(.loginItemNeedsApproval))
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
    @Test func fineAndSwitchedOffAccountsProduceNoSheet() async {
        // Arrange
        let suppression = RecordingSuppression()

        // Act
        let sheet = await QuitSheetModel.prepare(concerns: Self.quiet, suppression: suppression)

        // Assert
        #expect(sheet == nil)
    }

    /// Quitting makes nothing worse for an account whose notifications do not arrive even while Fabric is open: no
    /// permission to notify (the suite identities and a person who never allowed it), a session that ended, a stalled
    /// sync. None of them produces a sheet, alone or together, so the sheet never says Fabric "can't notify you while
    /// it's closed" where it cannot notify while open either.
    @Test func problemsQuittingDoesNotWorsenProduceNoSheet() async {
        // Arrange
        let degraded: [DeliveryProblem] = [
            .notificationsNotAuthorized(.notDetermined), .notificationsNotAuthorized(.denied), .notificationsNotAuthorized(.alertsOff),
            .sessionEnded, .syncStalled,
        ]
        let concerns = degraded.enumerated().map { index, problem in
            QuitConcern(
                account: try! AccountKey(String(repeating: "0", count: 31) + String(index)), name: "@p\(index):example.org", state: .degraded(problem))
        }

        // Act
        let sheet = await QuitSheetModel.prepare(concerns: concerns, suppression: RecordingSuppression())

        // Assert
        #expect(sheet == nil)
    }

    /// While the registrar is still starting or checking the background item, the sheet does not say it is not
    /// running: the agent may well be running, and the registrar has no finding yet. Once it has one, the reason is
    /// named.
    @Test func anAgentStillBeingCheckedIsNotNamedAsNotRunning() async throws {
        // Arrange
        let checking = QuitConcern(
            account: try AccountKey("00000000000000000000000000000007"), name: "@gus:example.org",
            state: .onlyWhileOpen(.agentNotRunning(.noLiveAgent)), registration: .inProgress)

        // Act
        let whileChecking = await QuitSheetModel.prepare(concerns: [checking], suppression: RecordingSuppression())
        let found = try #require(await QuitSheetModel.prepare(concerns: [Self.first], suppression: RecordingSuppression()))

        // Assert
        #expect(whileChecking == nil)
        #expect(
            found.state
                == .asking(QuitSheetContent(reasons: [QuitReason(problem: .agentNotRunning(.noLiveAgent), accounts: [Self.first], dontAskAgain: false)])))
    }

    /// Reasons are grouped across accounts and listed most important first.
    @Test func reasonsAreGroupedAcrossAccountsAndRankedByImportance() async throws {
        // Arrange
        let suppression = RecordingSuppression()

        // Act
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.second, Self.first, Self.third] + Self.quiet, suppression: suppression))

        // Assert
        #expect(
            sheet.state
                == .asking(
                    QuitSheetContent(reasons: [
                        QuitReason(problem: .loginItemNeedsApproval, accounts: [Self.second], dontAskAgain: false),
                        QuitReason(problem: .agentNotRunning(.noLiveAgent), accounts: [Self.first, Self.third], dontAskAgain: false),
                    ])))
    }

    /// A reason the user silenced is left out, and a sheet of only silenced reasons is not shown.
    @Test func silencedReasonsAreLeftOut() async throws {
        // Arrange
        let some = RecordingSuppression(silenced: ["agentNotRunning.noLiveAgent"])
        let all = RecordingSuppression(silenced: ["agentNotRunning.noLiveAgent", "loginItemNeedsApproval"])

        // Act
        let partial = try #require(await QuitSheetModel.prepare(concerns: [Self.first, Self.second], suppression: some))
        let none = await QuitSheetModel.prepare(concerns: [Self.first, Self.second], suppression: all)

        // Assert
        #expect(
            partial.state == .asking(QuitSheetContent(reasons: [QuitReason(problem: .loginItemNeedsApproval, accounts: [Self.second], dontAskAgain: false)])))
        #expect(none == nil)
    }

    /// Fix cancels the quit and names the fix of the most important reason.
    @Test func fixNamesTheFixOfTheMostImportantReason() async throws {
        // Arrange
        let approval = QuitConcern(
            account: try AccountKey("00000000000000000000000000000006"), name: "@fay:example.org",
            state: .onlyWhileOpen(.loginItemNeedsApproval))
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.first, approval], suppression: RecordingSuppression()))

        // Act
        sheet.fix()

        // Assert
        #expect(sheet.state == .decided(.fix(.openLoginItems)))
    }

    /// Quit Anyway remembers exactly the reasons the user ticked, then quits.
    @Test func quitAnywayRemembersTheTickedReasonsAndQuits() async throws {
        // Arrange
        let suppression = RecordingSuppression()
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.first, Self.second], suppression: suppression))
        sheet.toggleDontAskAgain(code: "loginItemNeedsApproval")

        // Act
        sheet.quitAnyway()
        await sheet.settled()
        let decided = sheet.state

        // Assert
        #expect(decided == .decided(.quit))
        #expect(suppression.suppressCalls == [["loginItemNeedsApproval"]])
    }

    /// Ticking a reason twice unticks it, and Quit Anyway with nothing ticked remembers nothing.
    @Test func tickingTwiceUnticksAndNothingTickedRemembersNothing() async throws {
        // Arrange
        let suppression = RecordingSuppression()
        let sheet = try #require(await QuitSheetModel.prepare(concerns: [Self.first], suppression: suppression))
        sheet.toggleDontAskAgain(code: "agentNotRunning.noLiveAgent")
        sheet.toggleDontAskAgain(code: "agentNotRunning.noLiveAgent")

        // Act
        sheet.quitAnyway()
        await sheet.settled()

        // Assert
        #expect(suppression.suppressCalls == [[]])
    }
}
