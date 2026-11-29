import AppKit
import FabricAccount
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricStrings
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
        let consent = try Self.fitted(facts)
        defer { consent.close() }
        let widths = consent.contentView.map { Self.buttonFaces(in: $0).mapValues(\.width) } ?? [:]
        let consentCancel = widths["Cancel"]

        // Assert
        #expect(questionCancel >= FormKit.dialogButtonMinimumWidth)
        #expect(consentCancel.map { abs($0 - questionCancel) <= 0.5 } == true, "the consent's buttons \(widths), the question's Cancel \(questionCancel) pt")
    }

    /// Sign Out's question and the Sign Out of All Devices consent beside it put Cancel at one place, as far from the
    /// sheet's trailing edge, and their red buttons at one width (B-78: Cancel sat at x 433 in one and 337.5 in the
    /// other, so a click at the first sheet's Cancel landed on the second's Sign Out of All Devices).
    @Test func theConsentsCancelStandsWhereTheSignOutQuestionsDoes() async throws {
        // Arrange
        let facts = DepartureConsentFacts(action: .signOutOfAllDevices, user: "@noor:example.org", offersErasure: false, keysAtRisk: nil)
        let question = PromptQuestion(
            title: "Sign out of @noor:example.org?", detail: "This Mac's conversations and keys for this account are removed.",
            confirm: DepartureAnswerRow.signOutTitle, cancel: "Cancel", destructive: true, defaultButton: .cancel, confirmSpan: .accountDeparture)
        let prompt = PromptSheet(question: question)
        let questionWindow = SheetPointerTests.laidOut(prompt.window)
        let consentWindow = try Self.fitted(facts)
        defer {
            questionWindow.close()
            consentWindow.close()
        }

        // Act
        let inQuestion = Self.answerRow(in: questionWindow, destructive: DepartureAnswerRow.signOutTitle)
        let inConsent = Self.answerRow(in: consentWindow, destructive: L10n.departureSignOutAllButton())

        // Assert
        let questionRow = try #require(inQuestion, "the question's Cancel and Sign Out")
        let consentRow = try #require(inConsent, "the consent's Cancel and Sign Out of All Devices")
        #expect(abs(questionRow.cancelFromTrailing - consentRow.cancelFromTrailing) <= 1, "\(questionRow) against \(consentRow)")
        #expect(abs(questionRow.destructiveWidth - consentRow.destructiveWidth) <= 0.5, "\(questionRow) against \(consentRow)")
    }

    /// Where a sheet's answer row stands: Cancel's leading edge from the window's trailing edge, and the red button's width.
    struct AnswerRow: CustomStringConvertible {
        /// Cancel's leading edge, measured from the window's trailing edge.
        let cancelFromTrailing: CGFloat
        /// The destructive button's width.
        let destructiveWidth: CGFloat
        /// Every button face found, by title.
        let faces: [String: CGRect]
        /// The row in words.
        var description: String { "Cancel \(cancelFromTrailing) pt from the trailing edge, the red button \(destructiveWidth) pt (\(faces))" }
    }

    /// The answer row of `window`: its dialog buttons' drawn faces, found by title among its views.
    static func answerRow(in window: NSWindow, destructive: String) -> AnswerRow? {
        guard let content = window.contentView else { return nil }
        content.layoutSubtreeIfNeeded()
        let faces = Self.buttonFaces(in: content)
        guard let cancel = faces["Cancel"], let red = faces[destructive] else {
            return nil
        }
        return AnswerRow(cancelFromTrailing: content.bounds.width - cancel.minX, destructiveWidth: red.width, faces: faces)
    }

    /// Every dialog button under `root`, by title: its drawn face (alignment rect) in `root`'s coordinates.
    static func buttonFaces(in root: NSView) -> [String: CGRect] {
        var faces: [String: CGRect] = [:]
        var remaining = root.subviews
        while let view = remaining.popLast() {
            if let button = view as? FormButton {
                faces[button.title] = button.convert(button.alignmentRect(forFrame: button.frame).offsetBy(dx: -button.frame.minX, dy: -button.frame.minY), to: root)
            }
            remaining.append(contentsOf: view.subviews)
        }
        return faces
    }

    /// The consent of `facts` in a window of its own fitted size, as the sheet takes it.
    static func fitted(_ facts: DepartureConsentFacts) throws -> NSWindow {
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let form = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: true, deactivate: false)
        let model = AccountFormModel(facts: form) { _ in }
        model.showDepartureSheet(.asking(facts))
        let host = NSHostingView(rootView: AccountDepartureSheet(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.layoutIfNeeded()
        return window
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
