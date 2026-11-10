import AppKit
import FabricAccount
import FabricCore
import FabricMedia
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings' sheets in Slack's dialog idiom (3.24.2): Change Password with its fields, with the strength line under New
/// Password, and its "Your password was changed." ending, light and dark; and the Photo sheet Account Information
/// presents, whose buttons VoiceOver presses.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsSheetRenders {
    /// The Change Password sheet's three states, in both appearances.
    @Test func changePasswordSheetRendersEachState() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-sheets")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
        let states: [(String, PasswordSheetState?)] = [
            ("change-password", nil),
            ("change-password-weak", .editing(newPassword: AccountFormCopy.passwordNeeds(["a number", "a symbol"]), other: nil)),
            ("change-password-changed", .changed),
        ]
        var written: [URL] = []

        // Act
        for (state, sheet) in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = AccountFormModel(facts: facts) { _ in }
                model.showPasswordSheet(sheet)
                let host = NSHostingController(rootView: ChangePasswordSheet(model: model))
                let window = FormsRenderFixtures.sheetWindow(host)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                let key = try RenderKey(surface: "s24-sheets", state: state, appearance: appearance)
                written.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder).png)
            }
        }

        // Assert
        #expect(written.count == states.count * 2)
        #expect(written.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    /// Settings' failure lines, light and dark (3.24.14's render sets): the failed writes of the name, Show when I'm
    /// online and the Status field under their rows; the failed block and unblock under the Blocked people card; and the
    /// encryption card whose overview could not be read, with Try Again in place of its rows.
    @Test func failureLinesRenderInBothAppearances() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-failures")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let failures: [(String, AccountFormFailure)] = [
            ("name-write-failed", AccountFormFailure(row: .name, sentence: AccountFormCopy.nameFailed, retry: .setName("Noor H"), attempt: 1)),
            ("show-online-write-failed", AccountFormFailure(row: .showOnline, sentence: AccountFormCopy.showOnlineFailed, retry: .showOnline(false), attempt: 1)),
            ("status-write-failed", AccountFormFailure(row: .status, sentence: AccountFormCopy.statusFailed, retry: .setStatus("In a meeting"), attempt: 1)),
        ]
        let people = [BlockedPerson(userId: "@ben:example.org", name: "Ben Ortiz")]
        let privacy: [(String, BlockFailure?, EncryptionRead)] = [
            ("block-failed", BlockFailure(sentence: PrivacyCopy.blockFailed("@sam:example.org"), retry: .block("@sam:example.org")), .loading),
            ("unblock-failed", BlockFailure(sentence: PrivacyCopy.unblockFailed("@ben:example.org"), retry: .unblock("@ben:example.org")), .loading),
            ("encryption-read-failed", nil, .failed),
        ]
        var written: [(RenderOutput, String)] = []

        // Act
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            for (state, failure) in failures {
                let facts = AccountFormFacts(
                    account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil,
                    contacts: nil, password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false, status: "", failure: failure)
                let view = FailurePane { SettingsPaneViews.accountInformation(AccountFormModel(facts: facts) { _ in }) }
                written.append((try SecurityRender.render(view, surface: "s24-failures", state: state, appearance: appearance, into: folder), failure.sentence))
            }
            for (state, failure, read) in privacy {
                let facts = PrivacyFacts(
                    account: account, server: "example.org", allowInvitations: nil, blocked: .listed(people), blockFailure: failure, sharingPolicy: nil)
                let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: nil, encryptionRead: read) { _ in }
                let view = FailurePane { SettingsPaneViews.privacy(model, settings: SettingsModel(), chooser: PanelFileChooser()) }
                written.append((try SecurityRender.render(view, surface: "s24-failures", state: state, appearance: appearance, into: folder), failure?.sentence ?? PrivacyCopy.encryptionUnreadable))
            }
        }

        // Assert
        #expect(written.count == (failures.count + privacy.count) * 2)
        for (output, sentence) in written {
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(sentence, in: lines), "\(sentence) not drawn in \(output.png.lastPathComponent): \(lines)")
        }
    }
}

extension SettingsSheetRenders {
    /// Account Information presents the Photo sheet (3.24.2) once Choose Photo… picked a picture: SwiftUI begins it on
    /// the window the form is in, titled Photo with Cancel and Save. VoiceOver's press of Cancel asks the form to close
    /// it, which uploads nothing (`closePhotoSheet`), and Save asks it to send the square behind the circle as the sheet
    /// opened it (`savePhoto`); the form closing it ends the sheet. The window reads as visible, since SwiftUI begins a
    /// sheet only on a shown window, and holds what is begun on it instead of asking the window server
    /// (`SheetHoldingWindow`); the buttons are pressed through SwiftUI's own accessibility elements (`DrawnTextReader`).
    @Test func accountInformationPresentsThePhotoSheetWhoseButtonsVoiceOverPresses() async throws {
        // Arrange
        DrawnTextReader.enable()
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false, photoEditable: true)
        var performed: [AccountFormAction] = []
        let form = AccountFormModel(facts: facts) { performed.append($0) }
        let image = try #require(ViewTreeIsland.bitmapContext(width: 40, height: 20)?.makeImage())
        let draft = ProfilePhotoDraft(file: URL(filePath: "/picked/photo.png"), image: image)
        let window = SheetHoldingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SettingsPaneViews.accountInformation(form))
        window.contentView = host
        host.setFrameSize(CGSize(width: 640, height: 900))
        host.layoutSubtreeIfNeeded()
        await SwiftUIElements.mainQueueTurn()
        let before = window.held.count

        // Act
        form.showPhotoSheet(draft)
        host.layoutSubtreeIfNeeded()
        await SwiftUIElements.mainQueueTurn()
        let sheet = try #require(window.held.first)
        let content = try #require(sheet.contentView)
        content.layoutSubtreeIfNeeded()
        let drawn = SwiftUIElements.labels(in: content)
        let cancelled = SwiftUIElements.press(AccountFormCopy.cancel, in: content)
        await SwiftUIElements.mainQueueTurn()
        let afterCancel = performed
        let saved = SwiftUIElements.press(AccountFormCopy.save, in: content)
        await SwiftUIElements.mainQueueTurn()
        form.showPhotoSheet(nil)
        host.layoutSubtreeIfNeeded()
        await SwiftUIElements.mainQueueTurn()
        await SwiftUIElements.mainQueueTurn()
        let ended = window.ended.map { $0 === sheet }
        window.close()

        // Assert
        #expect(before == 0)
        #expect(window.held.count == 1)
        #expect(drawn.contains(AccountFormCopy.photoSheetTitle), "\(drawn)")
        #expect(cancelled && saved)
        #expect(afterCancel == [.closePhotoSheet])
        #expect(performed == [.closePhotoSheet, .savePhoto(draft.openingCrop)])
        #expect(draft.openingCrop != .whole)
        #expect(ended == [true])
    }
}

/// A window that stands in for one on screen for SwiftUI's sheets: it reads as visible, so a hosted `.sheet` begins on
/// it, and it holds each sheet begun and records each one ended instead of asking the window server, so nothing shows
/// and no modal session starts.
private final class SheetHoldingWindow: NSWindow {
    /// The sheets begun, in order.
    private(set) var held: [NSWindow] = []
    /// The sheets ended, in order.
    private(set) var ended: [NSWindow] = []

    /// Visible, as the Settings window is while its form shows.
    override var isVisible: Bool {
        true
    }

    /// Holds `sheetWindow`.
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        held.append(sheetWindow)
    }

    /// Records `sheetWindow` ended.
    override func endSheet(_ sheetWindow: NSWindow) {
        ended.append(sheetWindow)
    }

    /// Records `sheetWindow` ended.
    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        ended.append(sheetWindow)
    }
}

/// SwiftUI's own accessibility elements under a hosting view, as VoiceOver reaches them once the enhanced interface is
/// on (`DrawnTextReader.enable()`): private classes that answer the accessibility messages without declaring the
/// protocol, so they are asked by name.
@MainActor
private enum SwiftUIElements {
    /// The deepest element visited, far beyond any sheet, so a cycle cannot loop.
    static let depthLimit = 64

    /// Every element under `view`, depth first.
    static func elements(under view: NSView) -> [NSObject] {
        var found: [NSObject] = []
        var pending: [(Any, Int)] = (view.accessibilityChildren() ?? []).map { ($0, 0) }
        while !pending.isEmpty {
            let (element, depth) = pending.removeFirst()
            guard let node = element as? NSObject, depth < depthLimit else {
                continue
            }
            found.append(node)
            pending.insert(contentsOf: (answer(of: node, "accessibilityChildren") as? [Any] ?? []).map { ($0, depth + 1) }, at: 0)
        }
        return found
    }

    /// The labels and values of the elements under `view`, in tree order.
    static func labels(in view: NSView) -> [String] {
        elements(under: view).compactMap { (answer(of: $0, "accessibilityLabel") as? String) ?? (answer(of: $0, "accessibilityValue") as? String) }
    }

    /// Presses the button labelled `label` under `view` as VoiceOver does; whether one was there and took the press.
    static func press(_ label: String, in view: NSView) -> Bool {
        let button = elements(under: view).first {
            answer(of: $0, "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue && answer(of: $0, "accessibilityLabel") as? String == label
        }
        return (button.flatMap { answer(of: $0, "accessibilityPerformPress") } as? Bool) ?? false
    }

    /// What `node` answers for the accessibility message `key`, when it answers it.
    static func answer(of node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }

    /// Runs the blocks the main queue holds now: SwiftUI begins and ends a sheet one main-queue turn after the update
    /// that asks for it.
    static func mainQueueTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
}

/// A pane's rows as Settings' content column draws them: the 496 pt measure with its 32 pt insets on `cardBackground`.
private struct FailurePane<Content: View>: View {
    /// The rows.
    let content: Content

    /// The rows of `content`.
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// The column.
    var body: some View {
        content.frame(width: PreferencesRows.measure, alignment: .leading).padding(.horizontal, 32).padding(.vertical, 24)
            .background(Color(nsColor: FabricColor.color(.fixed(.cardBackground))))
    }
}
