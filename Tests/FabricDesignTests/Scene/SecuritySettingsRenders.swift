import AppKit
import CoreText
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Security in Settings and the own-device line ([S14]'s part b, DESIGN.md 3.14.8, 3.14.12, 3.14.13, 3.24.6): the
/// encryption card's rows for each verdict and state, the devices list, and the own-device request line on the list
/// pane, each in light and dark, drawn by the production views from their content values. The card and the devices
/// list sit in a stand-in of the Settings content column (its 22 pt pane header and hairline, 32 pt insets, the 496 pt
/// measure) until W14.9's window hosts the slots; the line sits at the bottom of a list-pane strip, 8 pt above its edge.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SecuritySettingsRenders {
    /// The encryption card for an unverified Mac without recovery, a verified Mac with recovery and backup, an unverified
    /// Mac with a server backup (the verdict such a Mac gets, `backupUntrusted`) with and without a device to verify it,
    /// an untrusted backup on a verified Mac, a backup in progress, backup turned off on another device, an identity reset
    /// elsewhere with no device left to verify, and a guest; light and dark, with the unverified card also in Increase
    /// Contrast. Every render draws the card's rows; the unverified card reads that recovery waits for this Mac, with no
    /// Set Up Recovery… (only a verified Mac holds the keys it writes with), which a verified Mac without recovery offers;
    /// and an unverified Mac's backup line offers no Reset Key Backup….
    @Test func encryptionCardRendersEachState() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-settings")
        let states: [(String, SecurityEncryptionContent, SecuritySlot?)] = [
            ("encryption-unverified", Self.content(.thisDeviceUnverified(Self.options), .noSecretStorage, .unset, .notBackingUp), nil),
            ("encryption-verified", Self.content(.verified, .consistent, .enabled, .upToDate), nil),
            ("encryption-verified-no-recovery", Self.content(.verified, .noSecretStorage, .unset, .notBackingUp), nil),
            ("encryption-unverified-every-way", Self.content(.thisDeviceUnverified(try Self.everyWay()), .backupUntrusted, .enabled, .notBackingUp), nil),
            ("encryption-unverified-recovery-only", Self.content(.thisDeviceUnverified(Self.options), .backupUntrusted, .unset, .notBackingUp), nil),
            ("encryption-unverified-no-way", Self.content(.thisDeviceUnverified(Self.noWay), .noSecretStorage, .unset, .notBackingUp), nil),
            ("encryption-identity-changed", Self.content(.identityChanged(try Self.change()), .consistent, .enabled, .upToDate), nil),
            ("encryption-backup-untrusted", Self.content(.verified, .backupUntrusted, .enabled, .notBackingUp), nil),
            ("encryption-backing-up", Self.content(.verified, .consistent, .unset, .backingUp(remaining: 120)), nil),
            ("encryption-backup-off-elsewhere", Self.content(.verified, .backupDisabledByPreference, .disabled(.anotherDevice), .notBackingUp), nil),
            ("encryption-identity-reset-no-verifier", Self.content(.identityChanged(try Self.change()), .privateKeysMismatchPublished([]), .enabled, .notBackingUp), nil),
            ("encryption-turning-on-backup", Self.content(.verified, .consistent, .unset, .notBackingUp), .keyBackup),
            ("encryption-guest", SecurityEncryptionContent(thisMac: nil, recovery: nil, keyBackup: nil), nil),
        ]

        // Act
        var outputs: [RenderOutput] = []
        for (state, content, running) in states {
            for appearance in RenderSet.a.appearances {
                let view = SettingsColumn(title: "Privacy & security") {
                    PrefsSection(SecurityRowCopy.sectionTitle) { SecurityEncryptionCard(content: content, running: running) { _ in } }
                }
                outputs.append(try SecurityRender.render(view, surface: "s14-settings", state: state, appearance: appearance, into: folder))
            }
        }
        for appearance in RenderSet.c.appearances {
            let content = states[0].1
            let view = SettingsColumn(title: "Privacy & security") {
                PrefsSection(SecurityRowCopy.sectionTitle) { SecurityEncryptionCard(content: content, running: nil) { _ in } }
            }
            .environment(\.fabricContrast, .increased)
            outputs.append(
                try SecurityRender.render(view, surface: "s14-settings", state: "encryption-unverified", appearance: appearance, contrast: .high, into: folder))
        }
        _ = try DesignAudits.write(outputs, surface: "s14-settings", context: .other, into: folder)
        let words = RenderedText.texts(in: outputs[0].sidecar)
        let light = { (state: String) in RenderedText.texts(in: outputs[(states.firstIndex { $0.0 == state } ?? 0) * RenderSet.a.appearances.count].sidecar) }
        let everyWay = light("encryption-unverified-every-way")
        let offElsewhere = light("encryption-backup-off-elsewhere")
        let verifiedNoRecovery = light("encryption-verified-no-recovery")

        // Assert
        #expect(outputs.count == states.count * 2 + 2)
        #expect(RenderedText.contains(SecurityRowCopy.backupAwaitsThisMac, in: everyWay), "\(everyWay)")
        #expect(!RenderedText.contains("Reset Key Backup", in: everyWay), "\(everyWay)")
        #expect(RenderedText.contains(SecurityRowCopy.backupOffElsewhere, in: offElsewhere), "\(offElsewhere)")
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        #expect(RenderedText.contains(SecurityRowCopy.thisMacUnverified, in: words), "\(words)")
        #expect(RenderedText.contains(SecurityRowCopy.recoveryAwaitsThisMac, in: words), "\(words)")
        #expect(!RenderedText.contains("Set Up Recovery", in: words), "an unverified Mac offers a recovery it cannot write: \(words)")
        #expect(RenderedText.contains(SecurityRowCopy.recoveryMissing, in: verifiedNoRecovery), "\(verifiedNoRecovery)")
        #expect(RenderedText.contains("Set Up Recovery", in: verifiedNoRecovery), "\(verifiedNoRecovery)")
    }

    /// Every key storage verdict's line, fix and link (3.14.12), one Recovery row each in one card, light and dark.
    @Test func everyKeyStorageVerdictRendersItsLine() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-settings")
        let lines = try Self.verdicts.map(KeyStorageLine.init)

        // Act
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            let view = SettingsColumn(title: "Privacy & security") {
                PrefsSection("Recovery", description: "Each verdict of the key storage line.") { VerdictGallery(lines: lines) }
            }
            outputs.append(try SecurityRender.render(view, surface: "s14-settings", state: "key-storage-verdicts", appearance: appearance, into: folder))
        }
        let words = RenderedText.texts(in: outputs[0].sidecar)

        // Assert
        #expect(outputs.count == 2)
        for line in Set(lines.map(\.sentence)) {
            #expect(RenderedText.contains(line, in: words), "\(line) not drawn in \(words)")
        }
    }

    /// The shipped Devices pane shows listed, loading and failed states in light and dark, with identical reading
    /// order when the window is key or inactive.
    @Test func devicesListRendersSelectionAndLoading() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-settings")
        let now: Int64 = 1_700_000_000
        let sessions = try Self.deviceSessions(now: Date(timeIntervalSince1970: Double(now)))
        let time = ManualTimeSource(macStart: ServerInstant(milliseconds: now * 1_000)).timeSource
        let stages = UIAStageModel(time: time)
        let loaded = SessionsModel(manager: DeviceListFixture(listing: .listed(sessions)), stages: stages, time: time)
        let pending = SessionsModel(manager: DeviceListFixture(listing: .listed(sessions)), stages: stages, time: time)
        let failed = SessionsModel(manager: DeviceListFixture(listing: .failed(.offline)), stages: stages, time: time)
        let states: [(String, SessionsModel, ControlActiveState)] = [
            ("devices-key", loaded, .key), ("devices-not-key", loaded, .inactive),
            ("devices-loading", pending, .key), ("devices-failed", failed, .key),
        ]

        // Act
        loaded.load()
        failed.load()
        await loaded.settled()
        await failed.settled()
        var outputs: [RenderOutput] = []
        var drawn: [String: [String]] = [:]
        for (state, model, active) in states {
            for appearance in RenderSet.a.appearances {
                let view = SettingsColumn(title: "Account") {
                    SettingsPaneViews.devices(model) { _ in }
                }
                .environment(\.controlActiveState, active)
                let render = try SecurityRender.render(view, surface: "s14-settings", state: state, appearance: appearance, into: folder)
                outputs.append(render)
                drawn[state] = RenderedText.texts(in: render.sidecar)
            }
        }
        _ = try DesignAudits.write(outputs, surface: "s14-devices", context: .other, into: folder)

        // Assert
        #expect(outputs.count == 8)
        let words = try #require(drawn["devices-key"])
        #expect(RenderedText.contains("This Mac", in: words))
        #expect(RenderedText.contains("Last seen 2 days ago", in: words))
        #expect(drawn["devices-not-key"] == words)
        #expect(drawn["devices-loading"].map { RenderedText.contains(SessionsCopy.loading, in: $0) } == true)
        #expect(drawn["devices-failed"].map { RenderedText.contains(SessionsCopy.retry, in: $0) } == true)
    }

    /// The production card keeps a 52 pt slot and the persistent blue selection, even when Settings is inactive.
    @Test func devicesSelectionUsesTheSamePlateInsideSettings() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "devices-selection")
        let clock = ManualTimeSource(macStart: ServerInstant(milliseconds: 1_700_000_000_000)).timeSource
        let sessions = try Self.deviceSessions(now: Date(timeIntervalSince1970: 1_700_000_000))
        let models = SessionsModel(manager: DeviceListFixture(listing: .listed(sessions)), stages: UIAStageModel(time: clock), time: clock)
        models.load()
        await models.settled()

        // Act
        var readings: [(DesignRect, SRGBColour, SRGBColour, SRGBColour)] = []
        for appearance in RenderSet.a.appearances {
            let expected = try #require(SRGBColour(hex: appearance == .light ? "#1263A3" : "#004E76"))
            let view = SettingsColumn(title: "Account") { SettingsPaneViews.devices(models) { _ in } }
                .environment(\.controlActiveState, .inactive)
            let render = try SecurityRender.render(view, surface: "s14-settings", state: "selected-device", appearance: appearance, into: folder)
            let plate = try #require(render.sidecar.views.first { $0.className.contains("SettingsRowPlateView") })
            let scale = Double(render.pixels.scale)
            let y = Int((plate.frame.y + plate.frame.height / 2) * scale)
            let inside = try #require(render.pixels.colour(x: Int((plate.frame.x + 6) * scale), y: y))
            let clearance = try #require(render.pixels.colour(x: Int((plate.frame.x + 2) * scale), y: y))
            readings.append((plate.frame, inside, clearance, expected))
        }

        // Assert
        for (plate, inside, clearance, expected) in readings {
            #expect(plate.height == 52)
            #expect(inside.deltaE(to: expected) <= 2)
            #expect(clearance.deltaE(to: expected) > 2)
        }
    }

    /// `ownDeviceRequestLineKeepsItsVerb` (3.14.8): at the 200 pt minimum list width with a 40-character device name the
    /// line still draws "Wants to verify." whole (its ink spans exactly that sentence's glyphs) and its button Verify…,
    /// light and dark; in every form and width,
    /// down to the unsupported form at 200 pt, the button ends 16 pt from the pane's edge (its focus ring's frame in the
    /// sidecar).
    @Test func ownDeviceRequestLineKeepsItsVerb() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-line")
        let long = OwnDeviceRequestLine(deviceName: "Ava Chen's iPhone 15 Pro Max for Travels", methods: .supported)
        let states: [(String, OwnDeviceRequestLine, CGFloat)] = [
            ("own-device-long-name", long, 200),
            ("own-device-named", OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .supported), 300),
            ("own-device-truncated", OwnDeviceRequestLine(deviceName: "Ava Chen's Work iPhone", methods: .supported), 300),
            ("own-device-unnamed", OwnDeviceRequestLine(deviceName: nil, methods: .supported), 260),
            ("own-device-unsupported", OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .unsupported), 420),
            ("own-device-unsupported-300", OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .unsupported), 300),
            ("own-device-unsupported-200", OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .unsupported), 200),
            ("own-device-unnamed-200", OwnDeviceRequestLine(deviceName: nil, methods: .supported), 200),
        ]

        // Act
        var outputs: [RenderOutput] = []
        for (state, line, width) in states {
            for appearance in RenderSet.a.appearances {
                let view = ListPaneStrip(width: width) { OwnDeviceRequestLineView(line: line) { _ in } }
                outputs.append(try SecurityRender.render(view, surface: "s14-line", state: state, appearance: appearance, into: folder))
            }
        }
        let buttons = outputs.map { output in
            output.sidecar.views.filter { $0.className.contains("FocusRingView") }.map { $0.frame.x + $0.frame.width }
        }

        // Assert
        #expect(long.name?.count == 40)
        for (index, ends) in buttons.enumerated() {
            let (state, _, width) = states[index / RenderSet.a.appearances.count]
            #expect(ends == [Double(width - OwnDeviceRequestLineView.buttonTrailing)], "\(state) at \(width) pt: the button ends at \(ends)")
        }
        for output in outputs.prefix(2) {
            /* The sidecar holds the line's whole sentence (its label) and its button; the sentence itself is hidden
               from accessibility, so its ink is measured: from the text's leading edge to the button it spans exactly
               the glyphs of "Wants to verify.", the verb whole, as Core Text sets them in the line's type. */
            let drawnText = output.sidecar.drawnText
            #expect(drawnText.contains { $0.role == "AXGroup" && $0.text == long.sentence }, "\(drawnText)")
            #expect(RenderedText.hosted(long.action.title, role: "AXButton", in: output.sidecar).count == 1, "\(drawnText)")
            let button = output.sidecar.views.first { $0.className.contains("FocusRingView") }
            let sentence = button.flatMap { InkMeasure.span(in: Self.lineBand(of: output, before: $0.frame.x - OwnDeviceRequestLineView.buttonGap), of: output.criticPixels) }
            let drawn = try #require(sentence, "\(output.sidecar.render): no ink before the button")
            let wanted = Self.inkWidth(of: long.restWithoutName)
            #expect(abs(drawn.width - wanted) <= 1, "\(output.sidecar.render): the sentence's ink spans \(drawn), \(long.restWithoutName) spans \(wanted) pt")
            #expect(
                drawn.x - OwnDeviceRequestLineView.glyphLeading <= 1 || abs(drawn.x - OwnDeviceRequestLineView.textLeading) <= 1,
                "\(output.sidecar.render): the sentence starts at \(drawn.x)")
        }
    }

    /// The band of an own-device line render that holds the sentence: the line's 28 pt row, 8 pt above the strip's
    /// bottom, from the glyph column's leading edge to `end`, past the glyph column when the row draws its glyph (no
    /// ink between the glyph column and the text's leading edge).
    static func lineBand(of output: RenderOutput, before end: Double) -> DesignRect {
        let height = Double(output.sidecar.render.size.height)
        let row = DesignRect(x: 0, y: height - 8 - OwnDeviceRequestLineView.height, width: end, height: OwnDeviceRequestLineView.height)
        let column = OwnDeviceRequestLineView.glyphLeading + OwnDeviceRequestLineView.glyphColumn
        let gap = DesignRect(x: column + 1, y: row.y, width: OwnDeviceRequestLineView.textLeading - column - 2, height: row.height)
        let leading = InkMeasure.span(in: gap, of: output.criticPixels) == nil ? OwnDeviceRequestLineView.textLeading - 1 : OwnDeviceRequestLineView.glyphLeading - 1
        return DesignRect(x: leading, y: row.y, width: end - leading, height: row.height)
    }

    /// The width of the ink of `text` in the line's type: the bounds of its glyph paths as Core Text sets them.
    static func inkWidth(of text: String) -> Double {
        let attributed = NSAttributedString(string: text, attributes: [.font: FabricFont.font(.healthLine)])
        return Double(CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(attributed), .useGlyphPathBounds).width)
    }

    /// Verification choices of an unverified Mac.
    static let options = VerificationOptions(verifiers: [], recovery: .configured)
    /// An unverified Mac with no other device and no recovery: only Reset Identity… is left.
    static let noWay = VerificationOptions(verifiers: [], recovery: .notConfigured)

    /// An unverified Mac another device can verify, with recovery set up.
    static func everyWay() throws -> VerificationOptions {
        VerificationOptions(verifiers: [try DeviceId("PIXELEIGHT")], recovery: .configured)
    }

    /// The account's own identity changed on another device.
    static func change() throws -> IdentityChange {
        IdentityChange(
            previous: try Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31)),
            current: try Ed25519PublicKey(validating: [
                0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07, 0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23,
                0x25, 0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07, 0x51, 0x1a,
            ]), previousStanding: .pinned)
    }

    /// Every key storage verdict.
    static var verdicts: [CryptoConfigurationVerdict] {
        get throws {
            let key = try SecretStorageKeyId("k1")
            return [
                .consistent, .noSecretStorage, .crossSigningMissingFromSecretStorage, .secretEncryptedWithNonDefaultKey(.crossSigningMaster, key),
                .secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, [key]), .backupKeyMismatchesBackupVersion, .backupUntrusted,
                .publicKeysNotPublished(try IntentID(bytes: Array(repeating: 1, count: 16))), .privateKeysMismatchPublished([]), .backupDisabledByPreference,
            ]
        }
    }

    /// The card's content for a member account, composed as the pane composes it from its overview.
    static func content(_ identity: OwnIdentityState, _ verdict: CryptoConfigurationVerdict, _ choice: KeyBackupChoice, _ activity: KeyBackupActivity)
        -> SecurityEncryptionContent
    {
        let verifiers: [DeviceId] =
            switch identity {
            case .thisDeviceUnverified(let options): options.verifiers
            case .loading, .noIdentity, .verified, .identityChanged: []
            }
        let overview = SecurityOverview(
            identity: identity, recovery: .loaded(.configured), keyStorage: verdict, flows: [], backup: KeyBackupFacts(choice: choice, activity: activity),
            verifiers: verifiers)
        return SecurityEncryptionContent(overview, fullAccount: true)
    }

    /// This Mac, a verified phone seen two days ago and an unverified laptop seen five hours ago.
    static func deviceSessions(now: Date) throws -> [DeviceSession] {
        [
            DeviceSession(id: try DeviceId("TESTMAC"), name: UserText("Work Mac"), lastSeen: now, isCurrent: true, isVerified: true),
            DeviceSession(id: try DeviceId("TESTPHONE"), name: UserText("Work phone"), lastSeen: now - 2 * 86_400, isCurrent: false, isVerified: true),
            DeviceSession(id: try DeviceId("TESTLAPTOP"), name: UserText("Travel laptop"), lastSeen: now - 5 * 3_600, isCurrent: false),
        ]
    }
}

/// A read-only fixture for the real Sessions model and pane.
struct DeviceListFixture: DeviceManaging {
    /// The result returned for the device list request.
    let listing: DeviceListing

    /// Lists the devices or reports the scripted read failure.
    func list() async -> DeviceListing { listing }

    /// The account management policy is unknown.
    func policy() async -> AccountManagementPolicy { .unknown }

    /// The fixture never writes to devices.
    func rename(_ device: DeviceId, to name: String) async -> DeviceManagementOutcome { .cancelledByUser }

    /// The fixture has no rename to read back.
    func readBack(_ device: DeviceId) async -> DeviceReading { .unread }

    /// The fixture never signs a device out.
    func signOut(_ devices: [DeviceId], responder: any UIAResponder) async -> DeviceManagementOutcome { .cancelledByUser }

    /// The fixture has no old session offer to answer.
    func answerOldSessions(_ answer: OldSessionsAnswer) async -> DeviceManagementOutcome { .cancelledByUser }
}

/// Renders a SwiftUI view in a window of its fitting size whose titlebar view (traffic lights and its band) is taken
/// out, so nothing but the view draws: the column stands in for the right side of the Settings window, where the
/// traffic lights never sit.
@MainActor
enum SecurityRender {
    /// Renders `view` at its fitting size as `surface`/`state` in `appearance`.
    static func render(
        _ view: some View, surface: String, state: String, appearance: FabricTestHarness.DesignAppearance, contrast: DesignContrast = .standard,
        into folder: RenderRunFolder
    ) throws -> RenderOutput {
        let hosting = NSHostingView(rootView: view)
        hosting.safeAreaRegions = []
        let fitting = hosting.fittingSize
        let size = DesignSize(width: Int(fitting.width.rounded(.up)), height: Int(fitting.height.rounded(.up)))
        let window = FixtureWindows.make(size: size)
        window.titlebarSeparatorStyle = .none
        hosting.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        window.contentView = hosting
        for view in FrameView.of(window)?.subviews ?? [] where NSStringFromClass(type(of: view)).contains("Titlebar") {
            view.removeFromSuperview()
        }
        let key = try RenderKey(surface: surface, state: state, appearance: appearance, contrast: contrast, size: size)
        return try WindowRenderer.render(window, RenderRequest(key: key, set: contrast == .high ? .c : .a), into: folder)
    }
}

/// A stand-in of the Settings content column (3.24 pane layout): `cardBackground` edge to edge, the pane's name in
/// `prefsPaneTitle` 32 pt from the leading edge in a 52 pt header closed by a hairline, then the body 20 pt under it
/// with 32 pt insets, 560 pt wide (the 780 pt window less its 220 pt pane list).
struct SettingsColumn<Content: View>: View {
    /// The pane's name.
    let title: String
    /// The body.
    let content: Content

    /// A column titled `title`.
    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    /// The column.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsText(title, role: .prefsPaneTitle, colour: .fixed(.bodyText)).padding(.leading, 32).frame(height: 52)
            Rectangle().fill(Color(nsColor: FabricColor.color(.fixed(.hairline)))).frame(height: 1)
            content.padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 32)
        }
        .frame(width: 560, alignment: .leading)
        .background(Color(nsColor: FabricColor.color(.fixed(.cardBackground))))
    }
}

/// Every verdict's Recovery row, stacked in one card.
struct VerdictGallery: View {
    /// The lines.
    let lines: [KeyStorageLine]

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                VStack(alignment: .leading, spacing: 4) {
                    PrefsText(SecurityRowCopy.recoveryTitle, role: .prefsLabel, colour: .fixed(.bodyText))
                    RecoverySlotPreview(line: line)
                }
                .padding(.vertical, 14).padding(.horizontal, 16)
                if index < lines.count - 1 {
                    Rectangle().fill(Color(nsColor: FabricColor.color(.fixed(.hairline)))).frame(height: 1)
                }
            }
        }
        .frame(width: 496)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: FabricColor.color(.fixed(.hairline))), lineWidth: 1))
    }
}

/// The production Recovery slot for one line.
struct RecoverySlotPreview: View {
    /// The line.
    let line: KeyStorageLine

    /// The slot.
    var body: some View {
        RecoverySlot(line: line, busy: false) { _ in }
    }
}

/// A list-pane strip: `listWashOpaque`, the line 8 pt above its bottom edge ([C36]).
struct ListPaneStrip<Content: View>: View {
    /// The pane's width.
    let width: CGFloat
    /// The line.
    let content: Content

    /// A strip `width` wide.
    init(width: CGFloat, @ViewBuilder content: () -> Content) {
        self.width = width
        self.content = content()
    }

    /// The strip.
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            content.padding(.bottom, 8)
        }
        .frame(width: width, height: 84)
        .background(Color(nsColor: FabricColor.color(.theme(.listWashOpaque))))
    }
}
