import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import Testing

@testable import FabricUI

/// The quit alert (DESIGN.md 3.30.4): the system alert with one reason's sentence and its fix, or one row per reason.
@MainActor
struct QuitAlertTests {
    /// A concern of `name` with `problem`.
    static func concern(_ number: Int, _ name: String, _ problem: DeliveryProblem) throws -> QuitConcern {
        QuitConcern(account: try AccountKey(String(repeating: String(number), count: 32)), name: name, state: .onlyWhileOpen(problem))
    }

    /// One reason: its sentence is the informative text, the buttons are Quit Anyway (the default), Cancel and the fix
    /// leading, with "Don't ask again" as the suppression checkbox; the fix keeps Fabric running with that reason's fix,
    /// Cancel decides nothing to do, and Quit Anyway with the box ticked silences the reason. Two reasons: no
    /// informative text, Quit Anyway and Cancel only, and a row per reason whose own fix and checkbox act on it. One
    /// reason of two accounts names both.
    @Test func quitAlertListsEachReasonWithItsFix() async throws {
        // Arrange
        let loginItem = try Self.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let agent = try Self.concern(2, "@bo:example.org", .agentNotRunning(.noLiveAgent))
        let alsoLoginItem = try Self.concern(3, "@cy:example.org", .loginItemNeedsApproval)
        let suppression = RecordingSuppression()

        // Act
        let one = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: suppression))
        let oneAlert = QuitAlert(model: one)
        let titles = oneAlert.alert.buttons.map(\.title)
        let informative = oneAlert.alert.informativeText
        oneAlert.answer(.alertThirdButtonReturn)
        let fixed = one.state

        let cancelled = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: suppression))
        QuitAlert(model: cancelled).answer(.alertSecondButtonReturn)

        let silenced = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: suppression))
        let silencedAlert = QuitAlert(model: silenced)
        silencedAlert.alert.suppressionButton?.state = .on
        silencedAlert.answer(.alertFirstButtonReturn)
        await silenced.settled()

        let two = try #require(await QuitSheetModel.prepare(concerns: [loginItem, agent], suppression: RecordingSuppression()))
        let twoAlert = QuitAlert(model: two)
        let twoTitles = twoAlert.alert.buttons.map(\.title)
        let rowFixes = twoAlert.rows.map { $0.fix?.title }
        twoAlert.rows[1].fix?.performClick(nil)
        let rowFixed = two.state

        let shared = try #require(await QuitSheetModel.prepare(concerns: [loginItem, alsoLoginItem], suppression: RecordingSuppression()))
        let sharedText = QuitAlert(model: shared).alert.informativeText

        // Assert
        #expect(oneAlert.alert.messageText == "Fabric can't notify you while it's closed")
        #expect(titles == ["Quit Anyway", "Cancel", "Open Login Items…"])
        #expect(informative == BannerCopy.delivery(.loginItemNeedsApproval))
        #expect(oneAlert.alert.showsSuppressionButton && oneAlert.alert.suppressionButton?.title == "Don't ask again")
        #expect(fixed == .decided(.fix(.openLoginItems)))
        #expect(cancelled.state == .decided(.cancel))
        #expect(silenced.state == .decided(.quit))
        #expect(suppression.suppressCalls == [[DeliveryProblem.loginItemNeedsApproval.code]])
        #expect(twoTitles == ["Quit Anyway", "Cancel"])
        #expect(twoAlert.alert.informativeText.isEmpty && twoAlert.alert.accessoryView != nil)
        #expect(rowFixes == ["Open Login Items…", "Open Settings…"])
        #expect(rowFixed == .decided(.fix(.showSettings(.notifications))))
        #expect(sharedText.contains("@ada:example.org") && sharedText.contains("@cy:example.org"))
    }

    /// A row's fix in the several-reasons alert ends the alert at once, so it never stays open with the fix decided (the
    /// app-modal alert shown with no main window would otherwise keep running), and the answer the ended alert hands
    /// back changes nothing: Fabric stays open and carries out that row's fix, never a later Quit Anyway or Cancel.
    @Test func rowFixEndsTheAlert() async throws {
        // Arrange
        let loginItem = try Self.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let agent = try Self.concern(2, "@bo:example.org", .agentNotRunning(.noLiveAgent))
        let model = try #require(await QuitSheetModel.prepare(concerns: [loginItem, agent], suppression: RecordingSuppression()))
        let quit = QuitAlert(model: model)
        var ended: [NSApplication.ModalResponse] = []
        quit.end = { ended.append($0) }

        // Act
        quit.rows[0].fix?.performClick(nil)
        for response in ended {
            quit.answer(response)
        }
        quit.answer(.alertFirstButtonReturn)
        quit.answer(.alertSecondButtonReturn)

        // Assert
        #expect(ended == [QuitAlert.rowFixResponse])
        #expect(model.state == .decided(.fix(.openLoginItems)))
    }
}
