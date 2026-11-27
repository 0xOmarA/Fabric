import AppKit
import FabricAccount
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import SwiftUI
import Testing

/// The compact account consents use the same close availability in their fitted header and footer.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountDepartureRenders {
    /// Signs of progress remain while a consent is held, and only an available header Close sends an action.
    @Test func departureKeepsItsCompactMeasureAndRealCloseGate() async throws {
        // Arrange
        DrawnTextReader.enable()
        let account = SettingsAccount(
            key: try AccountKey(String(repeating: "c", count: 32)), userId: try UserId("@sender:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Sender", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: true, deactivate: true)
        let warning = "These room keys do not have a backup."
        let offered = DepartureConsentFacts(action: .signOutOfAllDevices, user: account.userId.rawValue, offersErasure: false, keysAtRisk: warning)
        let states: [(String, DepartureSheetState, String)] = [
            ("consent", .asking(offered), warning),
            ("held", .running(.signOutOfAllDevices, cancellable: false), L10n.departureSigningOut()),
            ("queued", .running(.deactivate, cancellable: true), L10n.departureDeactivating()),
            ("outcome", .outcome(.deactivate, ["The request has ended."], cancelRequest: false), "The request has ended."),
        ]
        let folder = try DesignRenders.folder(named: "account-departure")
        var warned: [(RenderOutput, String)] = []
        var actions: [AccountFormAction] = []

        // Act
        for (name, state, sentence) in states {
            let model = AccountFormModel(facts: facts) { actions.append($0) }
            model.showDepartureSheet(state)
            let view = AccountDepartureSheet(model: model)
            for set in [RenderSet.a, .c] {
                for appearance in set.appearances {
                    let output = try SecurityRender.render(
                        view, surface: "c-account-departure", state: name, appearance: appearance, contrast: set.contrast, into: folder)
                    warned.append((output, sentence))
                }
            }
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            _ = SwiftUIElements.press("Close", in: host)
            await SwiftUIElements.mainQueueTurn()
            window.close()
        }

        // Assert
        #expect(warned.count == 16)
        #expect(actions == [.closeDepartureSheet, .closeDepartureSheet, .closeDepartureSheet])
        for (output, sentence) in warned {
            #expect(output.sidecar.render.size.width == 480, "as wide as the window's Sign Out question (B-78)")
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(sentence, in: lines))
            if output.png.lastPathComponent.contains("consent") {
                let cancel = lines.lastIndex(of: L10n.departureCancel())
                let action = lines.lastIndex(of: L10n.departureSignOutAllButton())
                #expect(cancel != nil && action != nil && cancel! < action!, "Cancel leads (B-78): \(lines)")
            }
        }
    }
}
