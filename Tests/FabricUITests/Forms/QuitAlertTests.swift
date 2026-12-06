import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import Testing

@testable import FabricUI
import FabricTestScratchTesting

/// The quit dialog (DESIGN.md 3.30.4): Slack's confirm dialog (`states/046`) with one reason's sentence and its fix,
/// or one row per reason; never the system's alert.
@MainActor
struct QuitAlertTests {
    /// A concern of `name` with `problem`.
    static func concern(_ number: Int, _ name: String, _ problem: DeliveryProblem) throws -> QuitConcern {
        QuitConcern(account: try AccountKey(String(repeating: String(number), count: 32)), name: name, state: .onlyWhileOpen(problem))
    }

    /// A loaded dialog of `model` whose ends are counted in `ended`.
    static func dialog(_ model: QuitSheetModel, ended: @escaping @MainActor () -> Void = {}) -> QuitAlert {
        let quit = QuitAlert(model: model)
        quit.end = ended
        quit.loadViewIfNeeded()
        return quit
    }

    /// The repair and suppression controls belong to their warning in both dialog layouts.
    /// Cancel keeps Fabric running and Quit Anyway applies the selected suppressions.
    @Test func quitAlertListsEachReasonWithItsFix() async throws {
        // Arrange
        let loginItem = try Self.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let agent = try Self.concern(2, "@bo:example.org", .agentNotRunning(.noLiveAgent))
        let alsoLoginItem = try Self.concern(3, "@cy:example.org", .loginItemNeedsApproval)
        let suppression = RecordingSuppression()
        var ends = 0

        // Act
        let one = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: suppression))
        let oneAlert = Self.dialog(one) { ends += 1 }
        let titles = oneAlert.buttons.map(\.title)
        let defaultButton = oneAlert.buttons.last?.keyEquivalent
        let informative = oneAlert.sentence?.stringValue
        oneAlert.rows.first?.fix?.performClick(nil)
        let fixed = one.state

        let cancelled = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: suppression))
        Self.dialog(cancelled) { ends += 1 }.buttons.dropLast().last?.performClick(nil)

        let silenced = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: suppression))
        let silencedAlert = Self.dialog(silenced) { ends += 1 }
        silencedAlert.suppression?.box.performClick(nil)
        silencedAlert.buttons.last?.performClick(nil)
        await silenced.settled()

        let two = try #require(await QuitSheetModel.prepare(concerns: [loginItem, agent], suppression: RecordingSuppression()))
        let twoAlert = Self.dialog(two) { ends += 1 }
        let twoTitles = twoAlert.buttons.map(\.title)
        let rowFixes = twoAlert.rows.map { $0.fix?.title }
        try checked(1, of: twoAlert.rows, "the alert's rows").fix?.performClick(nil)
        let rowFixed = two.state

        let shared = try #require(await QuitSheetModel.prepare(concerns: [loginItem, alsoLoginItem], suppression: RecordingSuppression()))
        let sharedText = Self.dialog(shared).sentence?.stringValue ?? ""

        // Assert
        #expect(oneAlert.sheet?.titleLabel.stringValue == "Fabric can't notify you while it's closed")
        #expect(titles == ["Cancel", "Quit Anyway"])
        #expect(oneAlert.rows.first?.fix?.title == "Open Login Items…")
        #expect(defaultButton == "\r")
        #expect(informative == BannerCopy.delivery(.loginItemNeedsApproval))
        #expect(oneAlert.suppression?.words.stringValue == "Skip warnings about Login Items")
        #expect(fixed == .decided(.fix(.openLoginItems)))
        #expect(cancelled.state == .decided(.cancel))
        #expect(silenced.state == .decided(.quit))
        #expect(suppression.suppressCalls == [[DeliveryProblem.loginItemNeedsApproval.code]])
        #expect(twoTitles == ["Cancel", "Quit Anyway"])
        #expect(twoAlert.sentence == nil && twoAlert.suppression == nil)
        #expect(rowFixes == ["Open Login Items…", "Open Settings…"])
        #expect(rowFixed == .decided(.fix(.showSettings(.notifications))))
        #expect(sharedText.contains("@ada:example.org") && sharedText.contains("@cy:example.org"))
        #expect(ends == 4)
    }

    /// A healthy or unreadable account still makes it necessary to identify the account affected by a warning.
    @Test func quitReasonsIdentifyOnlyTheAffectedAccountsWhenSeveralAreSignedIn() async throws {
        // Arrange
        let affected = try Self.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let other = try Self.concern(2, "@bo:example.org", .agentNotRunning(.noLiveAgent))
        let healthy = QuitConcern(account: try AccountKey(String(repeating: "3", count: 32)), name: "@cy:example.org", state: .on)
        let suppression = RecordingSuppression()

        // Act
        let oneAffected = try #require(await QuitSheetModel.prepare(concerns: [affected, healthy], suppression: suppression))
        let unreadable = try #require(await QuitSheetModel.prepare(concerns: [affected], suppression: suppression, signedInAccountCount: 2))
        let bothAffected = try #require(await QuitSheetModel.prepare(concerns: [affected, other], suppression: suppression))
        let oneText = try #require(Self.dialog(oneAffected).sentence?.stringValue)
        let unreadableText = try #require(Self.dialog(unreadable).sentence?.stringValue)
        let reasons = Self.dialog(bothAffected).rows.map { $0.sentence.stringValue }

        // Assert
        #expect(oneText.contains(affected.name) && !oneText.contains(healthy.name))
        #expect(unreadableText == oneText)
        #expect(reasons.count == 2)
        #expect(reasons.filter { $0.contains(affected.name) && !$0.contains(other.name) }.count == 1)
        #expect(reasons.filter { $0.contains(other.name) && !$0.contains(affected.name) }.count == 1)
    }

    /// A row's fix in the several-reasons dialog ends the dialog at once, so it never stays open with the fix decided
    /// (the app-modal dialog shown with no main window would otherwise keep running), and a later Quit Anyway or Cancel
    /// changes nothing: Fabric stays open and carries out that row's fix.
    @Test func rowFixEndsTheAlert() async throws {
        // Arrange
        let loginItem = try Self.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let agent = try Self.concern(2, "@bo:example.org", .agentNotRunning(.noLiveAgent))
        let model = try #require(await QuitSheetModel.prepare(concerns: [loginItem, agent], suppression: RecordingSuppression()))
        var ends = 0
        let quit = Self.dialog(model) { ends += 1 }

        // Act
        try checked(0, of: quit.rows, "the alert's rows").fix?.performClick(nil)
        quit.buttons.last?.performClick(nil)
        quit.buttons.first?.performClick(nil)

        // Assert
        #expect(ends == 1)
        #expect(model.state == .decided(.fix(.openLoginItems)))
    }

    /// The class names of `view`'s tree.
    static func classes(in view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        return [NSStringFromClass(type(of: view))] + view.subviews.flatMap { classes(in: $0) }
    }
}
