import AppKit
import CoreText
import FabricAPI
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
@testable import FabricUI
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
    /// The live encryption pane renders each account's read, backup progress and guest capability state.
    @Test func encryptionCardRendersEachState() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-settings")
        let states: [(String, EncryptionRead)] = [
            ("encryption-unverified", .read(Self.overview(.thisDeviceUnverified(Self.options), .noSecretStorage, .unset, .notBackingUp))),
            ("encryption-verified", .read(Self.overview(.verified, .consistent, .enabled, .upToDate))),
            ("encryption-refresh-failed", .retained(Self.overview(.verified, .consistent, .enabled, .upToDate))),
            ("encryption-verified-no-recovery", .read(Self.overview(.verified, .noSecretStorage, .unset, .notBackingUp))),
            ("encryption-unverified-every-way", .read(Self.overview(.thisDeviceUnverified(try Self.everyWay()), .backupUntrusted, .enabled, .notBackingUp))),
            ("encryption-unverified-recovery-only", .read(Self.overview(.thisDeviceUnverified(Self.options), .backupUntrusted, .unset, .notBackingUp))),
            ("encryption-unverified-no-way", .read(Self.overview(.thisDeviceUnverified(Self.noWay), .noSecretStorage, .unset, .notBackingUp))),
            ("encryption-identity-changed", .read(Self.overview(.identityChanged(try Self.change()), .consistent, .enabled, .upToDate))),
            ("encryption-backup-untrusted", .read(Self.overview(.verified, .backupUntrusted, .enabled, .notBackingUp))),
            ("encryption-backing-up", .read(Self.overview(.verified, .consistent, .enabled, .backingUp(remaining: 120)))),
            ("encryption-backup-off-elsewhere", .read(Self.overview(.verified, .backupDisabledByPreference, .disabled(.anotherDevice), .notBackingUp))),
            ("encryption-identity-reset-no-verifier", .read(Self.overview(.identityChanged(try Self.change()), .privateKeysMismatchPublished([]), .enabled, .notBackingUp))),
            ("encryption-turning-on-backup", .read(Self.overview(.verified, .consistent, .unset, .notBackingUp))),
            ("encryption-guest", .loading),
        ]
        let unverified = try #require(states.first?.1)
        let time = ManualTimeSource().timeSource
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let actions = SecurityActionModel(account: key, gateway: RenderSecurityAction(), stages: UIAStageModel(time: time), time: time)

        // Act
        var outputs: [RenderOutput] = []
        var drawn: [String: [String]] = [:]
        for (state, read) in states {
            let running = state == "encryption-turning-on-backup"
            if running {
                actions.begin(.enableBackup)
            }
            for appearance in RenderSet.a.appearances {
                let card = try Self.encryption(read, guest: state == "encryption-guest", key: key, actions: running ? actions : nil)
                let view = SettingsColumn(title: "Privacy & security") {
                    PrefsSection(SecurityRowCopy.sectionTitle) { card }
                }
                let output = try SecurityRender.render(view, surface: "s14-settings", state: state, appearance: appearance, into: folder)
                outputs.append(output)
                drawn[state] = RenderedText.texts(in: output.sidecar)
            }
            if running {
                await actions.settled()
            }
        }
        for appearance in RenderSet.c.appearances {
            let card = try Self.encryption(unverified, guest: false, key: key)
            let view = SettingsColumn(title: "Privacy & security") {
                PrefsSection(SecurityRowCopy.sectionTitle) { card }
            }
            .environment(\.fabricContrast, .increased)
            outputs.append(
                try SecurityRender.render(view, surface: "s14-settings", state: "encryption-unverified", appearance: appearance, contrast: .high, into: folder))
        }
        _ = try DesignAudits.write(outputs, surface: "s14-settings", context: .other, into: folder)

        // Assert
        #expect(outputs.count == states.count * 2 + 2)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
        #expect(drawn["encryption-unverified-every-way"].map { RenderedText.contains(PrivacyCopy.backupUnreadable, in: $0) } == true)
        #expect(drawn["encryption-backup-off-elsewhere"].map { RenderedText.contains(PrivacyCopy.backupOffElsewhere, in: $0) } == true)
        #expect(drawn["encryption-turning-on-backup"].map { RenderedText.contains(SecurityCopy.working, in: $0) } == true)
        #expect(drawn["encryption-verified-no-recovery"].map { RenderedText.contains(PrivacyCopy.setUpRecovery, in: $0) } == true)
        let retained = try #require(drawn["encryption-refresh-failed"])
        for word in [PrivacyCopy.thisMac, PrivacyCopy.recovery, PrivacyCopy.keyBackup, PrivacyCopy.encryptionRetained, AccountFormCopy.tryAgain] {
            #expect(RenderedText.contains(word, in: retained))
        }
        let guest = try #require(drawn["encryption-guest"])
        #expect(RenderedText.contains(PrivacyCopy.messageKeys, in: guest))
        #expect(!RenderedText.contains(PrivacyCopy.keyBackup, in: guest))
    }

    /// Every key storage verdict's line, fix and link (3.14.12), one Recovery row each in one card, light and dark.
    @Test func everyKeyStorageVerdictRendersItsLine() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-settings")
        let lines = try Self.verdicts.map { verdict in
            EncryptionRows.recovery(Self.overview(.verified, verdict, .enabled, .notBackingUp))
        }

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
        for line in Set(lines.map(\.line)) {
            #expect(RenderedText.contains(line, in: words), "\(line) not drawn in \(words)")
        }
    }

    /// The Devices pane shows listed, loading and failed states in light and dark. Injected SwiftUI control states
    /// verify reading order while the window stays offscreen.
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
            ("devices-simulated-key", loaded, .key), ("devices-simulated-inactive", loaded, .inactive),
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
                    SessionsView(model: model, open: { _ in })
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
        let words = try #require(drawn["devices-simulated-key"])
        #expect(RenderedText.contains("This Mac", in: words))
        #expect(RenderedText.contains("Last seen 2 days ago", in: words))
        #expect(drawn["devices-simulated-inactive"] == words)
        #expect(drawn["devices-loading"].map { RenderedText.contains(SessionsCopy.loading, in: $0) } == true)
        #expect(drawn["devices-failed"].map { RenderedText.contains(SessionsCopy.retry, in: $0) } == true)
    }

    /// The Devices pane with another device chosen under each sign-out route the server can give it, with an old session
    /// of this Mac chosen in its own section, and with no session at all, in light and dark (C-334): Fabric's own Sign
    /// Out…, the account page's link with the website it opens, the two lines that say why there is none, Remove… and Not
    /// Now, and the empty list's sentence.
    @Test func devicesRendersEachSignOutRouteAndTheOldSessions() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "security-settings")
        let now: Int64 = 1_700_000_000
        let sessions = try Self.deviceSessions(now: Date(timeIntervalSince1970: Double(now)))
        let old = DeviceSession(id: try DeviceId("OLDLAPTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false))
        let time = ManualTimeSource(macStart: ServerInstant(milliseconds: now * 1_000)).timeSource
        let legacy = AccountManagementPolicy(
            versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(ServerCapabilities()), authMetadata: .confirmedAbsent)
        let cases: [(state: String, listing: [DeviceSession], management: AccountManagementPolicy, chosen: DeviceId?, line: String)] = [
            ("devices-native", sessions, legacy, sessions[1].id, SessionsCopy.signOut),
            ("devices-account-page", sessions, try Self.oauth([.deviceDelete]), sessions[1].id, SessionsCopy.pageLinkHelp(host: "auth.example.org")),
            ("devices-page-without-action", sessions, try Self.oauth([]), sessions[1].id, SessionsCopy.useManageAccount),
            ("devices-without-page", sessions, try Self.oauth([], page: false), sessions[1].id, SessionsCopy.serverSignsOutNoDevices),
            ("devices-old-session", sessions + [old], legacy, old.id, SessionsCopy.oldSessionsTitle),
            ("devices-empty", [], legacy, nil, SessionsCopy.noSessions),
        ]
        var models: [SessionsModel] = []
        for item in cases {
            let model = SessionsModel(
                manager: DeviceListFixture(listing: .listed(item.listing), management: item.management), stages: UIAStageModel(time: time), time: time)
            model.load()
            await model.settled()
            model.chosenDevice.value = item.chosen
            models.append(model)
        }

        // Act
        var outputs: [RenderOutput] = []
        var drawn: [String: [String]] = [:]
        for (item, model) in zip(cases, models) {
            for appearance in RenderSet.a.appearances {
                let view = SettingsColumn(title: "Account") {
                    SessionsView(model: model, open: { _ in })
                }
                let render = try SecurityRender.render(view, surface: "s14-settings", state: item.state, appearance: appearance, into: folder)
                outputs.append(render)
                drawn[item.state] = RenderedText.texts(in: render.sidecar)
            }
        }
        _ = try DesignAudits.write(outputs, surface: "s14-devices-routes", context: .other, into: folder)

        // Assert
        #expect(outputs.count == cases.count * RenderSet.a.appearances.count)
        for item in cases {
            let words = try #require(drawn[item.state])
            #expect(RenderedText.contains(item.line, in: words), "\(item.state): \(item.line) not drawn in \(words)")
        }
        #expect(drawn["devices-old-session"].map { RenderedText.contains(SessionsCopy.remove, in: $0) } == true)
        #expect(drawn["devices-old-session"].map { RenderedText.contains(SessionsCopy.rename, in: $0) } == false)
    }

    /// An OAuth server's account page listing `actions` at `https://auth.example.org/account`, or none (`page` false).
    private static func oauth(_ actions: [AccountManagementAction], page: Bool = true) throws -> AccountManagementPolicy {
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: page ? "https://auth.example.org/account" : nil,
            accountManagementActionsSupported: actions)
        return AccountManagementPolicy(versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(ServerCapabilities()), authMetadata: .known(metadata))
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
            let view = SettingsColumn(title: "Account") { SessionsView(model: models, open: { _ in }) }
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

    /// The overview read by the live encryption card.
    static func overview(_ identity: OwnIdentityState, _ verdict: CryptoConfigurationVerdict, _ choice: KeyBackupChoice, _ activity: KeyBackupActivity)
        -> SecurityOverview
    {
        let verifiers: [DeviceId] =
            switch identity {
            case .thisDeviceUnverified(let options): options.verifiers
            case .loading, .noIdentity, .verified, .identityChanged: []
            }
        return SecurityOverview(
            identity: identity, recovery: .loaded(verdict == .noSecretStorage ? .notConfigured : .configured),
            keyStorage: verdict, flows: [], backup: KeyBackupFacts(choice: choice, activity: activity), verifiers: verifiers,
            serverBackup: choice == .enabled ? .present : .absent
        )
    }

    /// The same account-bound encryption card Settings constructs.
    static func encryption(_ read: EncryptionRead, guest: Bool, key: AccountKey, actions: SecurityActionModel? = nil) throws -> EncryptionCard {
        let account = SettingsAccount(key: key, userId: try UserId("@fixture:example.org"), displayName: nil, access: guest ? .guest : .member)
        let facts = PrivacyFacts(account: account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: actions, encryptionRead: read) { _ in }
        return EncryptionCard(model: model, guest: guest)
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
    let listing: FabricPresentation.DeviceListing
    /// What the server allows; unknown unless a render says otherwise.
    var management = AccountManagementPolicy.unknown

    /// Lists the devices or reports the scripted read failure.
    func list() async -> FabricPresentation.DeviceListing { listing }

    /// The account management policy the render chose.
    func policy() async -> AccountManagementPolicy { management }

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

/// The live Recovery group for each projected storage verdict.
struct VerdictGallery: View {
    /// The status and actions for the individual verdicts.
    let lines: [EncryptionRow]

    /// The groups.
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                EncryptionGroupRow(PrivacyCopy.recovery, content: line, toggle: { _ in }, availability: { _ in .offered }) { _ in }
            }
        }
        .frame(width: 496)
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

/// Completes the in-process security action after its running frame has been rendered.
private struct RenderSecurityAction: SecurityOperating {
    /// Supplies a result without contacting a server.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        .completed(.done)
    }
}
