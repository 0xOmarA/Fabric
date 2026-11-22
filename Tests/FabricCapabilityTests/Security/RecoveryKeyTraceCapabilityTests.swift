import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestTime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Where the recovery key's words may live once first run ends (the lead's question, 2026-11-17): the pasteboard after
/// Copy (marked as a secret so clipboard managers neither show nor keep it, and cleared after
/// `SecretCopies.lifetime` unless something else was copied), and the pages and their sheet, which
/// hold the key's text, the typed last group, its field's undo stack and the accessibility values of both, all let go
/// when first run ends. A test pasteboard of its own stands in for the general one, which tests never touch.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryKeyTraceCapabilityTests {
    /// Signs `alice` in on a new account, makes the recovery key on Keep Your Messages Safe and copies it to a pasteboard
    /// of the test's own; returns the pages, the key and the pasteboard.
    static func copiedKey(_ app: CapabilityApp, _ alice: TestAccount) async throws -> (pages: FirstRunController, key: String, board: NSPasteboard) {
        _ = try await app.signIn(alice, keepingFirstRun: true)
        let window = try app.window
        let board = NSPasteboard(name: NSPasteboard.Name("fabric.recoverykey.\(UUID().uuidString)"))
        window.pane.pasteboard = board
        try await app.settle("Keep Your Messages Safe offered") { window.firstRun?.controller?.step == .keepSafe }
        await app.act { window.firstRun?.controller?.perform(.makeRecoveryKey) }
        try await app.settle("Keep Your Messages Safe with its key") {
            window.firstRun?.controller.map { pages in EncryptionRemindersCapabilityTests.key(on: pages.page) != nil } ?? false
        }
        let pages = try #require(window.firstRun?.controller)
        let key = try #require(EncryptionRemindersCapabilityTests.key(on: pages.page))
        await app.act { pages.perform(.copyRecoveryKey) }
        return (pages, key, board)
    }

    /// The marks of a secret on the pasteboard (nspasteboard.org): concealed and transient.
    static let marks: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
    ]

    /// `copiedKey`, then first run finished, holding the pages and their sheet only weakly: what was copied, the key, the
    /// pasteboard, and the pages and sheet while anything else holds them.
    static func copiedAndFinished(
        _ app: CapabilityApp, _ alice: TestAccount
    ) async throws -> (copied: String?, key: String, board: NSPasteboard, pages: Weakly<FirstRunController>, sheet: Weakly<NSWindow>) {
        let (pages, key, board) = try await copiedKey(app, alice)
        let copied = board.string(forType: .string)
        let shownPages = Weakly(pages)
        let sheet = Weakly(try app.window.firstRun?.shownSheet)
        try await finish(app, pages, key: key)
        return (copied, key, board, shownPages, sheet)
    }

    /// Types the key's last group, continues, skips Get Notified's two halves and presses Done.
    static func finish(_ app: CapabilityApp, _ pages: FirstRunController, key: String) async throws {
        let lastGroup = String(key.split(separator: " ").last ?? "")
        await app.act {
            pages.pageView.onEdit(.lastGroup, lastGroup)
            pages.perform(.keyWasSaved)
        }
        try await app.settle("Get Notified shown") { pages.step == .notify }
        await app.act { pages.perform(.skipStep) }
        await app.act { pages.perform(.skipStep) }
        await app.act { pages.perform(.finish) }
    }

    /// Copy puts the key on the pasteboard marked as a secret; first run ends before the person pastes, and its pages
    /// and sheet are let go at once; the key stays on the pasteboard for its time and then goes.
    @Test func copiedKeyIsMarkedSecretOutlivesFirstRunAndGoesAfterItsTime() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let (copied, key, board, shownPages, sheet) = try await Self.copiedAndFinished(app, alice)
            let copiedAt = app.time.continuous.now
            let types = Set(board.types ?? [])

            // Act
            try await app.settle("first run let go") { (try? app.window.firstRun) == nil }
            let keptAfterFirstRun = board.string(forType: .string)
            try await app.server.timeline.advance(by: SecretCopies.lifetime)
            try await app.settle("the copied key cleared") { board.string(forType: .string) == nil }
            let waited = copiedAt.duration(to: app.time.continuous.now)

            // Assert
            #expect(copied == key)
            #expect(types.isSuperset(of: Self.marks), "\(types)")
            #expect(keptAfterFirstRun == key, "the key stays for its time after first run ends")
            #expect(waited >= SecretCopies.lifetime)
            #expect(shownPages.value == nil, "the pages, with the key's text and the typed group, were let go")
            #expect(sheet.value == nil, "the sheet, with its fields' undo stack, was let go")
        }
    }

    /// Something else copied after the key is never cleared when the key's time is over.
    @Test func somethingCopiedAfterTheKeyStays() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let (_, _, board) = try await Self.copiedKey(app, alice)
            let copiedAt = app.time.continuous.now

            // Act
            board.clearContents()
            board.setString("a note the person copied", forType: .string)
            try await app.server.timeline.advance(by: SecretCopies.lifetime + .seconds(1))
            try await app.settle("the copied key's time over") {
                copiedAt.duration(to: app.time.continuous.now) > SecretCopies.lifetime
            }
            let kept = board.string(forType: .string)

            // Assert
            #expect(kept == "a note the person copied")
        }
    }

    /// Fabric quits within the key's time: the key leaves the pasteboard with it.
    @Test func copiedKeyGoesWhenFabricQuits() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let (_, key, board) = try await Self.copiedKey(app, alice)
            let copied = board.string(forType: .string)

            // Act
            try await app.quit()
            let afterQuit = board.string(forType: .string)

            // Assert
            #expect(copied == key)
            #expect(afterQuit == nil)
        }
    }

    /// Settings › Privacy & Security's Copy beside a recovery key it made copies it as first run does: marked as a
    /// secret, and gone after its time.
    @Test func keyCopiedFromSettingsIsMarkedAndGoesAfterItsTime() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice, keepingFirstRun: true)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let window = try app.window
            let board = NSPasteboard(name: NSPasteboard.Name("fabric.recoverykey.settings.\(UUID().uuidString)"))
            window.pane.pasteboard = board
            _ = try await app.openPrivacyAndSecurity()
            let actions = try app.session.settings.securityActions
            await app.act { actions.begin(.setUpRecovery(.randomKey)) }
            try await app.settle("the recovery key shown") { (try? app.session.settings.showsRecoveryKey) == true }
            guard case .finished(_, .completed(.recoveryKeyCreated(let made?))) = actions.state else {
                Issue.record("Set Up Recovery ended \(actions.state)")
                return
            }
            let key = made.revealForRecovery()

            // Act
            await app.act { actions.copySecret(key) }
            let copied = board.string(forType: .string)
            let types = Set(board.types ?? [])
            try await app.server.timeline.advance(by: SecretCopies.lifetime)
            try await app.settle("the copied key cleared") { board.string(forType: .string) == nil }

            // Assert
            #expect(copied == key)
            #expect(types.isSuperset(of: Self.marks), "\(types)")
        }
    }
}

/// A weak reference a test hands around without keeping what it names alive.
final class Weakly<Value: AnyObject> {
    /// What it names, while anything else holds it.
    weak var value: Value?

    /// A reference to `value`.
    init(_ value: Value?) {
        self.value = value
    }
}
