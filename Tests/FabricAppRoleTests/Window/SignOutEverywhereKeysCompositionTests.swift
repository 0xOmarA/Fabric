import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Sign Out of All Devices? in the window's Settings pane (DESIGN 3.30.5, Y-38): the consent warns about message keys
/// when the account's store cannot say whether they are backed up, and draws no warning when it says none is at risk. The
/// pane reads the risk through the window's process parts (`WindowProcessParts.signOutRisk`, the store's own read by
/// default), where the test makes the read fail as a store that cannot answer does.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignOutEverywhereKeysCompositionTests {
    /// The card's sentence when the backup's state could not be read.
    static let unread = "Fabric couldn't check whether your message keys are backed up. If they are not, you will lose access to your encrypted messages."

    /// The store cannot answer: Sign Out of All Devices… opens its consent with the "couldn't check" card.
    @Test func anUnreadableBackupStateWarnsInTheConsent() async throws {
        // Arrange
        let unreadable: @Sendable (ReaderPool) async -> SignOutRisk? = { _ in nil }

        // Act
        let facts = try await Self.consent(readingRisk: unreadable)

        // Assert
        #expect(facts?.action == .signOutOfAllDevices)
        #expect(facts?.keysAtRisk == Self.unread)
    }

    /// The store answers, and this Mac holds no message key a backup lacks: the consent draws no card.
    @Test func aStoreWithNoKeyAtRiskDrawsNoCard() async throws {
        // Arrange
        let storeRead: @Sendable (ReaderPool) async -> SignOutRisk? = { await SignOutRisk.read(from: $0) }

        // Act
        let facts = try await Self.consent(readingRisk: storeRead)

        // Assert
        #expect(facts?.action == .signOutOfAllDevices)
        #expect(facts != nil && facts?.keysAtRisk == nil)
    }

    /// Sign Out of All Devices… and then Deactivate Account… while the first consent's key read is still running: the
    /// Deactivate consent, opened second, stays when the read ends. Before, the late read replaced it with Sign Out of All
    /// Devices? under the person's cursor.
    @Test func aConsentWhoseKeyReadEndsLastNeverReplacesTheOneShown() async throws {
        // Arrange
        let gate = HeldGate()
        let held: @Sendable (ReaderPool) async -> SignOutRisk? = { readers in
            await gate.pass()
            return await SignOutRisk.read(from: readers)
        }
        let (open, listing, parts) = try await SettingsOpenersCompositionTests.launch(benFirst: false) { scene, _ in
            SettingsOpenersCompositionTests.answerLegacyFacts(scene)
        }
        var process = SettingsOpenersCompositionTests.parts(parts, listing: listing)
        process.signOutRisk = held
        open.window.processParts = process
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        let security = open.session.settings.accountSecurity
        await open.scene.settle { security.actions.signOutEverywhere == .native && security.actions.deactivation == .native }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        open.window.present(.signOutOfAllDevices, for: key)
        await open.scene.settle { gate.waiting == 1 }
        open.window.present(.deactivate, for: key)
        await open.scene.settle { form.departureSheet != nil }
        let second = form.departureSheet?.action

        // Act
        gate.release()
        _ = await open.scene.rest()
        let shown = form.departureSheet?.action
        await open.close()

        // Assert
        #expect(second == .deactivate)
        #expect(shown == .deactivate)
    }

    /// Opens Account Information of the launch account on a legacy server, whose Sign Out of All Devices… the server takes,
    /// with the risk read by `readingRisk`, and presses Sign Out of All Devices… through the window's departure slot, the
    /// path of the pane's button; returns the consent's facts once it asks.
    static func consent(readingRisk: @escaping @Sendable (ReaderPool) async -> SignOutRisk?) async throws -> DepartureConsentFacts? {
        let (open, listing, parts) = try await SettingsOpenersCompositionTests.launch(benFirst: false) { scene, _ in
            SettingsOpenersCompositionTests.answerLegacyFacts(scene)
        }
        var process = SettingsOpenersCompositionTests.parts(parts, listing: listing)
        process.signOutRisk = readingRisk
        open.window.processParts = process
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        let security = open.session.settings.accountSecurity
        await open.scene.settle { security.actions.signOutEverywhere == .native }
        open.window.present(.signOutOfAllDevices, for: key)
        await open.scene.settle { form.departureSheet != nil }
        let sheet = form.departureSheet
        await open.close()
        guard case .asking(let facts)? = sheet else {
            Issue.record("the consent did not ask: \(String(describing: sheet))")
            return nil
        }
        return facts
    }
}
