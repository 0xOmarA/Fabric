import AppKit
import FabricAccount
import FabricCore
import FabricPlatform
import FabricPresentation
@testable import FabricUI
import SwiftUI
import Testing

/// The Sign Out of All Devices? consent as AppKit hosts it (DESIGN 3.30.5, Y-38): the consent's keys-at-risk sentence
/// reaches the drawn sheet as its warning card, read where an assistive tool reads it, and a consent without one draws
/// no such card.
@MainActor
@Suite
struct DepartureWarningCardTests {
    /// The sentence a consent carries when the backup's state could not be read.
    static let unread = "Fabric couldn't check whether your message keys are backed up. If they are not, you will lose access to your encrypted messages."

    /// The card carries the consent's sentence; without one the sheet shows no part of it.
    @Test func theConsentsKeysSentenceIsDrawnAsItsCard() async throws {
        // Arrange
        let withCard = DepartureConsentFacts(action: .signOutOfAllDevices, user: "@noor:example.org", offersErasure: false, keysAtRisk: Self.unread)
        let withoutCard = DepartureConsentFacts(action: .signOutOfAllDevices, user: "@noor:example.org", offersErasure: false, keysAtRisk: nil)
        AssistiveClient.announce()
        defer { AssistiveClient.withdraw() }

        // Act
        let warned = try await Self.texts(of: withCard)
        let plain = try await Self.texts(of: withoutCard)

        // Assert
        #expect(warned.contains { $0.contains(Self.unread) }, "the sheet reads \(warned)")
        #expect(!plain.contains { $0.contains("couldn't check") }, "the sheet reads \(plain)")
        #expect(plain.contains { $0.contains("@noor:example.org") }, "the sheet reads \(plain)")
    }

    /// Sign Out of All Devices? draws its Cancel as wide as Sign Out's question draws its own face (`PromptSheet`, at
    /// least 80 pt; its frame keeps room for the focus ring): the two sign-out sheets put their buttons alike (B-78:
    /// Cancel was 69 pt here and 80 there).
    @Test func theConsentsCancelIsAsWideAsTheSignOutQuestions() async throws {
        // Arrange
        let facts = DepartureConsentFacts(action: .signOutOfAllDevices, user: "@noor:example.org", offersErasure: false, keysAtRisk: nil)
        let device = try DeviceId("LAPTOP7")
        let session = DeviceSession(id: device, name: UserText("Travel Laptop"), lastSeen: nil, isCurrent: false)
        let prompt = PromptSheet(question: SessionsCopy.signOutQuestion([device], in: [session]))
        let window = SheetPointerTests.laidOut(prompt.window)
        AssistiveClient.announce()
        defer {
            AssistiveClient.withdraw()
            window.close()
        }

        // Act
        let cancel = try #require(prompt.cancelButton)
        let questionCancel = cancel.alignmentRect(forFrame: cancel.frame).width
        let widths = try await Self.buttonWidths(of: facts)
        let consentCancel = widths["Cancel"]

        // Assert
        #expect(questionCancel >= FormKit.dialogButtonMinimumWidth)
        #expect(consentCancel.map { abs($0 - questionCancel) <= 0.5 } == true, "the consent's buttons \(widths), the question's Cancel \(questionCancel) pt")
    }

    /// The widths of the hosted consent's buttons, by name, as an assistive tool reads their frames.
    static func buttonWidths(of facts: DepartureConsentFacts) async throws -> [String: CGFloat] {
        var widths: [String: CGFloat] = [:]
        try await hosted(facts) { node in
            if node.role == "AXButton", let width = node.frame?.width, !node.label.isEmpty {
                widths[node.label] = width
            }
        }
        return widths
    }

    /// Walks the hosted consent of `facts` as an assistive tool, once SwiftUI built its tree.
    static func hosted(_ facts: DepartureConsentFacts, visit: (AccessibilityElement) -> Void) async throws {
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let form = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: true, deactivate: false)
        let model = AccountFormModel(facts: form) { _ in }
        model.showDepartureSheet(.asking(facts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AccountDepartureSheet(model: model).frame(width: 520, height: 600))
        window.layoutIfNeeded()
        defer { window.close() }
        guard await VerificationStepsAccessibilityTests.treesBuilt(in: window), let root = AccessibilityElement(window) else {
            return
        }
        SuiteDriverCommands.walk([root], depth: 40) { node in
            visit(node.element)
            return true
        }
    }

    /// Every text the hosted consent of `facts` gives an assistive tool, once SwiftUI built its tree.
    static func texts(of facts: DepartureConsentFacts) async throws -> [String] {
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let form = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: true, deactivate: false)
        let model = AccountFormModel(facts: form) { _ in }
        model.showDepartureSheet(.asking(facts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AccountDepartureSheet(model: model).frame(width: 520, height: 600))
        window.layoutIfNeeded()
        defer { window.close() }
        guard await VerificationStepsAccessibilityTests.treesBuilt(in: window), let root = AccessibilityElement(window) else {
            return []
        }
        var texts: [String] = []
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            texts += [element.title, element.label, element.value].filter { !$0.isEmpty }
            return true
        }
        return texts
    }
}
