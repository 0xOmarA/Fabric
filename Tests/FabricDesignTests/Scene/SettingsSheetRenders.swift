import AppKit
import FabricAccount
import FabricCore
import FabricE2EE
import FabricMedia
import FabricPresentation
import FabricTestTime
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import SwiftUI
import Synchronization
import Testing

/// Settings' sheets in Slack's dialog idiom (3.24.2): Change Password with its fields, with the strength line under New
/// Password, and its "Your password was changed." ending, light and dark; and the Photo sheet's buttons as VoiceOver
/// presses them.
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
                let fitting = host.sizeThatFits(in: CGSize(width: 520, height: 900))
                let size = DesignSize(width: Int(fitting.width.rounded(.up)), height: Int(fitting.height.rounded(.up)))
                let key = try RenderKey(surface: "s24-sheets", state: state, appearance: appearance, size: size)
                written.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder).png)
            }
        }

        // Assert
        #expect(written.count == states.count * 2)
        #expect(written.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    /// The report identifies its real target and actual destination at both shipped widths.
    @Test func reportsShowTheirExactTargetAndReceivingServer() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "report-target")
        let room = try RoomId("!plans:example.org")
        let server = try ServerName("reports.example.org")
        let preview = MessagePreview(sender: "Noor Haddad", senderID: "@noor:example.org", time: "9:23 AM", text: "Travel plans for Tuesday")
        let cases: [(String, ReportTarget, String?, MessagePreview?, String, String, Int)] = [
            ("report-message", .event(room, try EventId("$message:example.org")), nil, preview, "Report Message", "Travel plans for Tuesday", 420),
            ("report-room", .room(room), "Design Review", nil, "Report “Design Review”", "doesn't remove anything", 460),
            ("report-person", .user(try UserId("@noor:example.org")), "Noor", nil, "Report Noor", "doesn't block Noor", 460),
        ]
        var outputs: [(String?, Int, [String], String, String, Int)] = []

        // Act
        for (state, target, name, message, title, identifyingWords, width) in cases {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = ReportModel(target: target, reporter: QuietReporter(), time: ManualTimeSource().timeSource)
                let subject = ReportSubject(target: target, server: server, name: name, preview: message)
                let controller = FormHosting.report(model, subject: subject) {}
                let window = FormsRenderFixtures.sheetWindow(controller)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                let size = controller.view.fittingSize
                window.setContentSize(size)
                let key = try RenderKey(surface: "s24-sheets", state: state, appearance: appearance, size: DesignSize(width: Int(size.width), height: Int(size.height.rounded(.up))))
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                let words = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
                outputs.append((controller.title, Int(size.width), words, title, identifyingWords, width))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == cases.count * 2)
        for (controllerTitle, width, words, title, identifyingWords, expectedWidth) in outputs {
            #expect(controllerTitle == title && width == expectedWidth)
            #expect(RenderedText.contains(title, in: words))
            #expect(RenderedText.contains("reports.example.org", in: words))
            #expect(RenderedText.contains(identifyingWords, in: words))
            #expect(RenderedText.contains("Reason (Optional)", in: words))
        }
    }

    /// The security sheets and the report form in Slack's dialog (j06, 3.24.6, ES 1.8.1): Set up recovery with Slack's
    /// radios, Enter recovery key and Export message keys with labelled fields in Slack's input chrome, and Report with
    /// its sentence, Slack's text area and its buttons, light and dark. Each reads its sentence-case title and its
    /// controls (a radio's title is its mark's accessibility label), and none draws a system radio group, secure field
    /// bezel or push button: the radios are Slack's marks on `NSButton`s with no title, and every button is a hosted
    /// SwiftUI button in Slack's style.
    @Test func securitySheetsAndReportRenderInSlacksDialog() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-sheets")
        let account = try AccountKey(String(repeating: "a", count: 32))
        let actions = SecurityActionModel(account: account, gateway: QuietSecurity(), stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        let report = ReportModel(target: .room(try RoomId("!plans:example.org")), reporter: QuietReporter(), time: ManualTimeSource().timeSource)
        let subject = ReportSubject(target: report.target, server: try ServerName("example.org"), name: "Plans")
        let sheets: [(String, () -> NSViewController, [String])] = [
            ("set-up-recovery", { NSHostingController(rootView: SecurityInputSheetView(sheet: .setUpRecovery, actions: actions, chooser: PanelFileChooser()) {}) },
             ["Set up recovery", "Make a recovery key for me", "Use a passphrase", "Cancel", "Continue"]),
            ("enter-recovery", { NSHostingController(rootView: SecurityInputSheetView(sheet: .enterRecovery, actions: actions, chooser: PanelFileChooser()) {}) },
             ["Enter recovery key", "Recovery key", "Cancel", "Continue"]),
            ("export-keys", { NSHostingController(rootView: SecurityInputSheetView(sheet: .exportKeys, actions: actions, chooser: PanelFileChooser()) {}) },
             ["Export message keys", "File", "Choose File", "Passphrase", "Repeat passphrase"]),
            ("report", { FormHosting.report(report, subject: subject) {} }, ["Report “Plans”", "administrators of example.org", "Cancel", "Report"]),
        ]
        var outputs: [(RenderOutput, [String], String)] = []

        // Act
        for (state, make, words) in sheets {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let window = FormsRenderFixtures.sheetWindow(make())
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                window.setContentSize(window.contentView?.fittingSize ?? .zero)
                let size = window.contentView?.fittingSize ?? .zero
                let key = try RenderKey(
                    surface: "s24-sheets", state: state, appearance: appearance, size: DesignSize(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))))
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), words, state))
            }
        }

        // Assert
        #expect(outputs.count == sheets.count * 2)
        for (output, words, state) in outputs {
            let labels = output.sidecar.views.compactMap { $0.accessibility?.label }
            let texts = RenderedText.texts(in: output.sidecar) + labels
            for word in words {
                #expect(RenderedText.contains(word, in: texts), "\(state): \(word) not drawn in \(texts)")
            }
            let systemControls = output.sidecar.views.filter { view in
                ["NSSecureTextField", "NSMatrix", "NSPopUpButton"].contains { view.className.hasSuffix($0) }
            }
            #expect(systemControls.isEmpty, "\(state) draws \(systemControls.map(\.className))")
            #expect(!output.sidecar.views.contains { $0.className.contains("ProgressIndicator") }, "\(state) draws the system's spinner")
        }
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
                    contacts: nil, password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false, status: "", failures: [failure.row: failure])
                let view = FailurePane { AccountInformationTab(model: AccountFormModel(facts: facts) { _ in }, settings: nil) }
                written.append((try SecurityRender.render(view, surface: "s24-failures", state: state, appearance: appearance, into: folder), failure.sentence))
            }
            for (state, failure, read) in privacy {
                let facts = PrivacyFacts(
                    account: account, server: "example.org", allowInvitations: nil, blocked: .listed(people), blockFailure: failure, sharingPolicy: nil)
                let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: nil, encryptionRead: read) { _ in }
                let view = FailurePane { PrivacyPane(model: model, accountPicker: nil, chooser: PanelFileChooser(), avatars: nil, presentTransfer: nil) }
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

    /// Privacy & Security's This Mac row while this Mac publishes its first identity (row K11), light and dark: "Setting up
    /// your cross-signing identity…" with the progress mark and no Create Identity; past the bound the plain row with
    /// Create Identity; once published, the verified line.
    @Test func thisMacRowRendersWhileItsIdentityIsPublished() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-this-mac")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = PrivacyFacts(account: account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let states: [(String, SecurityOverview, String, Bool)] = [
            ("this-mac-identity-publishing", Self.thisMac(.noIdentity, .publishing), SecurityPaneCopy.settingUpIdentity, false),
            ("this-mac-identity-overdue", Self.thisMac(.noIdentity, .overdue), SecurityPaneCopy.noIdentity, true),
            ("this-mac-identity-published", Self.thisMac(.verified, .none), PrivacyCopy.macVerified, false),
        ]
        var written: [(RenderOutput, String, Bool)] = []

        // Act
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            for (state, overview, line, offersCreate) in states {
                let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: nil, encryptionRead: .read(overview)) { _ in }
                let view = FailurePane { PrivacyPane(model: model, accountPicker: nil, chooser: PanelFileChooser(), avatars: nil, presentTransfer: nil) }
                written.append((try SecurityRender.render(view, surface: "s24-this-mac", state: state, appearance: appearance, into: folder), line, offersCreate))
            }
        }

        // Assert
        #expect(written.count == states.count * 2)
        for (output, line, offersCreate) in written {
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(line, in: lines), "\(line) not drawn in \(output.png.lastPathComponent): \(lines)")
            #expect(RenderedText.contains(SecurityPaneCopy.createIdentity, in: lines) == offersCreate, "\(output.png.lastPathComponent): \(lines)")
        }
    }

    /// An overview of a member account with recovery not set up, `identity` and `publishing`.
    static func thisMac(_ identity: OwnIdentityState, _ publishing: IdentityPublishing) -> SecurityOverview {
        SecurityOverview(identity: identity, recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage, flows: [], identityPublishing: publishing)
    }

    /// Send message keys to (3.24.6) with each of the account's choices, light and dark: the pop-up shows the choice, and
    /// the line under it is the risk of the most open choice, every device, and the general help under the others, each
    /// followed by what widening the choice opens: the last week's messages.
    @Test func sendKeysToRendersEachChoiceWithItsLine() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-send-keys")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        var written: [(RenderOutput, SharingPolicy)] = []

        // Act
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            for (policy, _) in PrivacyCopy.sharingPolicies {
                let facts = PrivacyFacts(account: account, server: "example.org", allowInvitations: nil, blocked: .listed([]), sharingPolicy: policy)
                let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: nil, encryptionRead: .loading) { _ in }
                let view = FailurePane { PrivacyPane(model: model, accountPicker: nil, chooser: PanelFileChooser(), avatars: nil, presentTransfer: nil) }
                let state = policy.name.reduce(into: "") { $0 += $1.isUppercase ? "-" + $1.lowercased() : String($1) }
                written.append((try SecurityRender.render(view, surface: "s24-send-keys", state: state, appearance: appearance, into: folder), policy))
            }
        }

        // Assert
        #expect(written.count == PrivacyCopy.sharingPolicies.count * 2)
        for (output, policy) in written {
            let lines = RenderedText.texts(in: output.sidecar)
            let title = PrivacyCopy.sharingPolicies.first { $0.policy == policy }?.title ?? ""
            let line = policy == .allDevices ? PrivacyCopy.sendKeysEveryoneHelp : PrivacyCopy.sendKeysHelp
            let other = policy == .allDevices ? PrivacyCopy.sendKeysHelp : PrivacyCopy.sendKeysEveryoneHelp
            #expect(RenderedText.contains(title, in: lines), "\(title) not drawn in \(output.png.lastPathComponent): \(lines)")
            #expect(RenderedText.contains(line, in: lines), "\(line) not drawn in \(output.png.lastPathComponent): \(lines)")
            #expect(!RenderedText.contains(other, in: lines), "\(other) drawn in \(output.png.lastPathComponent): \(lines)")
            #expect(RenderedText.contains(PrivacyCopy.sendKeysWidening, in: lines), "the widening line not drawn in \(output.png.lastPathComponent): \(lines)")
        }
    }
}

extension SettingsSheetRenders {
    /// Mistake: the Photo sheet's crop never drawn at its zoom bounds (C-290): a white picture with a green square a
    /// fifth of its side at its middle is drawn at 1×, the whole picture in the circle and the square 40 pt across, and
    /// at 4×, the square 160 pt across over most of the circle, light and dark (`photo-crop-1x`, `photo-crop-4x`). The
    /// green at 4× covers at least eight times its area at 1× (about sixteen in the geometry); a sheet that ignored the
    /// zoom draws it the same.
    @Test func photoCropRendersAtItsZoomBounds() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-sheets")
        let context = try #require(ViewTreeIsland.bitmapContext(width: 40, height: 40))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        context.setFillColor(CGColor(srgbRed: 0, green: 0.78, blue: 0, alpha: 1))
        context.fill(CGRect(x: 16, y: 16, width: 8, height: 8))
        let image = try #require(context.makeImage())
        let draft = ProfilePhotoDraft(file: URL(filePath: "/picked/photo.png"), image: image)
        var zoomed = ProfilePhotoFrame(pixels: CGSize(width: 40, height: 40))
        zoomed.zoom(to: ProfilePhotoFrame.zooms.upperBound)

        // Act
        var green: [String: Int] = [:]
        var outputs: [RenderOutput] = []
        for (state, frame) in [("photo-crop-1x", ProfilePhotoFrame?.none), ("photo-crop-4x", zoomed)] {
            for appearance in RenderSet.a.appearances {
                let view = ProfilePhotoSheet(draft: draft, frame: frame) { _ in }
                let output = try SecurityRender.render(view, surface: "s24-sheets", state: state, appearance: appearance, into: folder)
                outputs.append(output)
                green[state, default: 0] += Self.greenPixels(in: try #require(PNGPixels.read(output.png, scale: 2)))
            }
        }

        // Assert
        #expect(outputs.count == 4)
        let small = try #require(green["photo-crop-1x"])
        let large = try #require(green["photo-crop-4x"])
        #expect(small > 0, "\(green)")
        #expect(large >= small * 8, "\(green)")
    }

    /// How many pixels of `pixels` are the picture's green.
    static func greenPixels(in pixels: RenderPixels) -> Int {
        (0..<pixels.height).reduce(0) { count, y in
            count + (0..<pixels.width).filter { x in
                guard let colour = pixels.colour(x: x, y: y) else {
                    return false
                }
                return colour.green > 0.6 && colour.red < 0.25 && colour.blue < 0.25
            }.count
        }
    }

    /// The Photo sheet's buttons as VoiceOver presses them (3.24.2), through SwiftUI's own accessibility elements of the
    /// hosted sheet (`DrawnTextReader`): titled Photo, its Cancel asks the form to close it, which uploads nothing
    /// (`closePhotoSheet`), and its Save asks the form to send the square behind the circle as the sheet opened it
    /// (`savePhoto`). That Account Information presents the sheet is ProfilePhotoTests' (FabricUITests).
    @Test func photoSheetsCancelAndSaveAsVoiceOverPressesThem() async throws {
        // Arrange
        DrawnTextReader.enable()
        var performed: [AccountFormAction] = []
        let image = try #require(ViewTreeIsland.bitmapContext(width: 40, height: 20)?.makeImage())
        let draft = ProfilePhotoDraft(file: URL(filePath: "/picked/photo.png"), image: image)
        let host = NSHostingView(rootView: ProfilePhotoSheet(draft: draft) { performed.append($0) })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 480), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()

        // Act
        let drawn = SwiftUIElements.labels(in: host)
        let cancelled = SwiftUIElements.press(AccountFormCopy.cancel, in: host)
        await SwiftUIElements.turns { performed.count >= 1 }
        let afterCancel = performed
        let saved = SwiftUIElements.press(AccountFormCopy.save, in: host)
        await SwiftUIElements.turns { performed.count >= 2 }
        window.close()

        // Assert
        #expect(drawn.contains(AccountFormCopy.photoSheetTitle), "\(drawn)")
        #expect(cancelled && saved)
        #expect(afterCancel == [.closePhotoSheet])
        #expect(performed == [.closePhotoSheet, .savePhoto(draft.openingCrop)])
        #expect(draft.openingCrop != .whole)
    }
}

/// SwiftUI's own accessibility elements under a hosting view, as VoiceOver reaches them once the enhanced interface is
/// on (`DrawnTextReader.enable()`): private classes that answer the accessibility messages without declaring the
/// protocol, so they are asked by name.
@MainActor
enum SwiftUIElements {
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

    /// Runs the blocks the main queue holds now, so what a press queued has run.
    static func mainQueueTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    /// Runs main-queue turns until `reached` holds, at most `bound` of them: the effect a SwiftUI act asks for (a sheet
    /// begun, a button's action run) comes a turn or more after it, and a test that counts turns fails or passes early
    /// when SwiftUI's schedule changes. Records an issue when the bound passes first, so the test fails instead of
    /// hanging.
    static func turns(
        until reached: () -> Bool, bound: Int = 50, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        for _ in 0..<bound {
            if reached() {
                return
            }
            await mainQueueTurn()
        }
        if !reached() {
            Issue.record("the effect did not come within \(bound) main-queue turns", sourceLocation: sourceLocation)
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

/// A security gateway the renders never call: the sheets only collect input.
private struct QuietSecurity: SecurityOperating {
    /// Refuses.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        .refused(.recoveryNotLoaded)
    }
}

/// A reporter the renders never call: the form stays where it is drawn.
private struct QuietReporter: Reporting {
    /// Records the report.
    func submit(_ target: ReportTarget, reason: String) async -> ReportSubmission {
        .recorded(ReportTicket(bytes: [1]))
    }

    /// Answers sent.
    func end(of ticket: ReportTicket) async -> ReportOutcome {
        .sent
    }

    /// Takes it back.
    func withdraw(_ ticket: ReportTicket) async -> ReportWithdrawal {
        .withdrawn
    }
}

extension SettingsSheetRenders {
    /// A passphrase being made is typed twice (A10): Export message keys draws Repeat passphrase under Passphrase; while
    /// the two differ the sheet says so under the second and Continue starts nothing; once they match it starts the export
    /// with that passphrase. Both fields are filled through Accessibility, as a password manager or Voice Control fills
    /// them. Import message keys, which enters a passphrase rather than making one, has one field.
    @Test func aPassphraseBeingMadeIsTypedTwiceAndBothFieldsTakeAnAssistantsFill() async throws {
        // Arrange
        DrawnTextReader.enable()
        let calls = PassphraseSheetCalls()
        let destination = URL(filePath: "/exported/keys.txt")
        let actions = SecurityActionModel(
            account: try AccountKey(String(repeating: "a", count: 32)), gateway: RecordingExport(calls: calls), stages: UIAStageModel(time: ManualTimeSource().timeSource),
            time: ManualTimeSource().timeSource)
        let export = Self.hosted(SecurityInputSheetView(sheet: .exportKeys, actions: actions, chooser: AnsweringChooser(destination: destination)) {})
        let importing = Self.hosted(SecurityInputSheetView(sheet: .importKeys, actions: actions, chooser: AnsweringChooser(destination: destination)) {})
        let chose = SwiftUIElements.press(SecurityPaneCopy.chooseFile, in: export.host)
        await SwiftUIElements.mainQueueTurn()
        let fields = Self.secureFields(under: export.host)
        let importFields = Self.secureFields(under: importing.host)
        try #require(fields.count == 2, "the export sheet draws \(fields.count) passphrase fields")

        // Act
        fields[0].setAccessibilityValue("correct horse battery")
        fields[1].setAccessibilityValue("correct horse batery")
        await SwiftUIElements.mainQueueTurn()
        export.host.layoutSubtreeIfNeeded()
        let differing = SwiftUIElements.labels(in: export.host)
        let differingPress = SwiftUIElements.press(SecurityCopy.confirm, in: export.host)
        await SwiftUIElements.mainQueueTurn()
        let afterDiffering = calls.actions
        fields[1].setAccessibilityValue("correct horse battery")
        await SwiftUIElements.mainQueueTurn()
        export.host.layoutSubtreeIfNeeded()
        let matching = SwiftUIElements.labels(in: export.host)
        let matchingPress = SwiftUIElements.press(SecurityCopy.confirm, in: export.host)
        await SwiftUIElements.mainQueueTurn()
        await actions.settled()
        export.window.close()
        importing.window.close()

        // Assert
        #expect(chose)
        #expect(importFields.count == 1)
        #expect(differing.contains(SecurityCopy.repeatPassphraseField), "\(differing)")
        #expect(differing.contains(SecurityCopy.passphrasesDiffer), "\(differing)")
        #expect(!differingPress)
        #expect(afterDiffering.isEmpty)
        #expect(!matching.contains(SecurityCopy.passphrasesDiffer), "\(matching)")
        #expect(matchingPress)
        #expect(calls.actions == [.exportKeys(destination: destination, passphrase: Passphrase("correct horse battery"))])
    }

    /// Set Up Recovery with a passphrase asks for it twice too: choosing Use a passphrase draws both fields; differing,
    /// Continue starts nothing; matching, it sets recovery up with that passphrase. A random key asks for no passphrase.
    @Test func aRecoveryPassphraseIsTypedTwice() async throws {
        // Arrange
        DrawnTextReader.enable()
        let calls = PassphraseSheetCalls()
        let actions = SecurityActionModel(
            account: try AccountKey(String(repeating: "a", count: 32)), gateway: RecordingExport(calls: calls), stages: UIAStageModel(time: ManualTimeSource().timeSource),
            time: ManualTimeSource().timeSource)
        let sheet = Self.hosted(SecurityInputSheetView(sheet: .setUpRecovery, actions: actions, chooser: AnsweringChooser(destination: URL(filePath: "/x"))) {})
        let randomFields = Self.secureFields(under: sheet.host).count
        let passphraseChoice = try #require(
            Self.buttons(under: sheet.host).first { $0.accessibilityLabel() == SecurityCopy.passphraseChoice }, "no Use a passphrase radio")

        // Act
        passphraseChoice.performClick(nil)
        await SwiftUIElements.mainQueueTurn()
        sheet.host.setFrameSize(sheet.host.fittingSize)
        sheet.host.layoutSubtreeIfNeeded()
        let fields = Self.secureFields(under: sheet.host)
        try #require(fields.count == 2, "Use a passphrase draws \(fields.count) fields")
        fields[0].setAccessibilityValue("tall trees whisper")
        fields[1].setAccessibilityValue("tall trees whispr")
        await SwiftUIElements.mainQueueTurn()
        let differingPress = SwiftUIElements.press(SecurityCopy.confirm, in: sheet.host)
        await SwiftUIElements.mainQueueTurn()
        fields[1].setAccessibilityValue("tall trees whisper")
        await SwiftUIElements.mainQueueTurn()
        let matchingPress = SwiftUIElements.press(SecurityCopy.confirm, in: sheet.host)
        await SwiftUIElements.mainQueueTurn()
        await actions.settled()
        sheet.window.close()

        // Assert
        #expect(randomFields == 0)
        #expect(!differingPress)
        #expect(matchingPress)
        #expect(calls.actions == [.setUpRecovery(.passphrase(Passphrase("tall trees whisper")))])
    }

    /// The buttons under `view`, depth first.
    static func buttons(under view: NSView) -> [NSButton] {
        view.subviews.flatMap { subview in [subview as? NSButton].compactMap(\.self) + buttons(under: subview) }
    }

    /// The secure fields under `view`, depth first.
    static func secureFields(under view: NSView) -> [AccessibleSecureField] {
        view.subviews.flatMap { subview in [subview as? AccessibleSecureField].compactMap(\.self) + secureFields(under: subview) }
    }

    /// `view` in a borderless window at its fitting size, laid out.
    static func hosted(_ view: some View) -> (host: NSView, window: NSWindow) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }
}

/// The actions a security gateway was asked for, in order.
private final class PassphraseSheetCalls: Sendable {
    /// The log.
    private let log = Mutex<[SecurityAction]>([])

    /// The actions so far.
    var actions: [SecurityAction] {
        log.withLock { $0 }
    }

    /// Records `action`.
    func record(_ action: SecurityAction) {
        log.withLock { $0.append(action) }
    }
}

/// A gateway that records each action and answers an export as written.
private struct RecordingExport: SecurityOperating {
    /// Where the calls go.
    let calls: PassphraseSheetCalls

    /// Records and answers.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        calls.record(action)
        return .completed(.exported(sessions: 1))
    }
}

/// A chooser whose save panel answers `destination` at once and whose open panel is cancelled.
private struct AnsweringChooser: FileChoosing {
    /// The place the save panel answers.
    let destination: URL

    /// Answers `destination`.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(destination)
    }

    /// Cancelled.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }

    /// Cancelled.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(nil)
    }
}

extension SettingsSheetRenders {
    /// Privacy & Security after a recovery key was made and not confirmed (A9): the Recovery row says the key is waiting
    /// to be saved and offers Show Recovery Key…, and the status strip shows the key with the field for its last group,
    /// Later and I Saved It, light and dark. I Saved It is off, and pressing it as VoiceOver does asks nothing of the
    /// account, until the field holds the key's last group, filled through Accessibility as an assistive application
    /// fills it; a wrong group leaves it off. Then it asks to forget exactly the key shown.
    @Test func keptRecoveryKeyIsConfirmedOnlyWithItsLastGroup() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "settings-recovery-key")
        let shown = "EsTc LW2K PGiF wKEo 5mQn Abcd Efgh Jkmn Pqrs Tuvw Xyz2 3456"
        let calls = SecurityCalls()
        let gateway = KeptKeySecurity(key: RecoveryKeyText(shown), calls: calls)
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let actions = SecurityActionModel(account: account.key, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        let overview = SecurityOverview(identity: .verified, recovery: .loaded(.configured), keyStorage: .consistent, flows: [], serverBackup: .present, recoveryKeyNotSaved: true)
        let facts = PrivacyFacts(account: account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: actions, encryptionRead: .read(overview)) { _ in }
        actions.begin(.showKeptRecoveryKey)
        await actions.settled()
        let view = FailurePane { PrivacyPane(model: model, accountPicker: nil, chooser: PanelFileChooser(), avatars: nil, presentTransfer: nil) }
        var outputs: [RenderOutput] = []
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            outputs.append(try SecurityRender.render(view, surface: "s24", state: "recovery-key-not-saved", appearance: appearance, into: folder))
        }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let field = try #require(Self.views(AccessibleTextField.self, under: host).first, "no fillable field for the last group")

        // Act
        let drawn = RenderedText.texts(in: outputs[0].sidecar) + SwiftUIElements.labels(in: host)
        let emptyPress = SwiftUIElements.press(SecurityCopy.recoveryKeySaved, in: host)
        await SwiftUIElements.mainQueueTurn()
        field.setAccessibilityValue("Xyz3")
        host.layoutSubtreeIfNeeded()
        await SwiftUIElements.mainQueueTurn()
        let wrongPress = SwiftUIElements.press(SecurityCopy.recoveryKeySaved, in: host)
        await SwiftUIElements.mainQueueTurn()
        let beforeRight = calls.actions
        field.setAccessibilityValue("3456")
        host.layoutSubtreeIfNeeded()
        await SwiftUIElements.mainQueueTurn()
        let rightPress = SwiftUIElements.press(SecurityCopy.recoveryKeySaved, in: host)
        await SwiftUIElements.mainQueueTurn()
        await actions.settled()
        window.close()

        // Assert
        #expect(outputs.count == 2)
        for words in [PrivacyCopy.recoveryKeyNotSaved, PrivacyCopy.showRecoveryKey, shown, SecurityCopy.later, SecurityCopy.recoveryKeySaved] {
            #expect(RenderedText.contains(words, in: drawn), "\(words) not drawn: \(drawn)")
        }
        #expect(!emptyPress && !wrongPress, "I Saved It took a press before the last group was typed")
        #expect(beforeRight == [.showKeptRecoveryKey])
        #expect(rightPress)
        #expect(calls.actions == [.showKeptRecoveryKey, .confirmRecoveryKeySaved(RecoveryKeyText(shown))])
        #expect(actions.state == .finished(.confirmRecoveryKeySaved(RecoveryKeyText(shown)), .completed(.recoveryKeyConfirmed)))
    }

    /// Every view of `type` under `view`, depth first.
    static func views<T: NSView>(_ type: T.Type, under view: NSView) -> [T] {
        view.subviews.flatMap { subview in [subview as? T].compactMap(\.self) + views(type, under: subview) }
    }
}

/// The actions a security gateway was asked for, in order.
private final class SecurityCalls: Sendable {
    /// The log.
    private let log = Mutex<[SecurityAction]>([])

    /// The actions so far.
    var actions: [SecurityAction] {
        log.withLock { $0 }
    }

    /// Records `action`.
    func record(_ action: SecurityAction) {
        log.withLock { $0.append(action) }
    }
}

/// A gateway that keeps `key` as the made recovery key waiting to be saved: Show Recovery Key… answers it, the
/// confirmation forgets it.
private struct KeptKeySecurity: SecurityOperating {
    /// The kept key.
    let key: RecoveryKeyText
    /// Where the calls go.
    let calls: SecurityCalls

    /// Records and answers.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        calls.record(action)
        switch action {
        case .showKeptRecoveryKey: return .completed(.keptRecoveryKey(key))
        case .confirmRecoveryKeySaved: return .completed(.recoveryKeyConfirmed)
        default: return .refused(.recoveryNotLoaded)
        }
    }
}
