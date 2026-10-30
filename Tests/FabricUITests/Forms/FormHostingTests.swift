import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricRuntime
import Foundation
import FabricTestTime
import Testing

@testable import FabricUI

/// A banner actions stand-in that records the buttons pressed.
final class RecordingBannerActions: BannerActions {
    /// The buttons pressed.
    private(set) var pressed: [BannerButton] = []

    /// Records the button.
    func perform(_ button: BannerButton) {
        pressed.append(button)
    }
}

/// An empty storage access for the hosting tests.
struct EmptyDamagedStateAccess: DamagedUIStateAccess {
    /// Nothing is kept.
    func damagedFiles() async throws(DamagedStateFailure) -> [DamagedUIFile] { [] }
    /// Nothing to read.
    func salvageDrafts(from file: DamagedUIFile) async throws(DamagedStateFailure) -> DraftSalvage {
        DraftSalvage(drafts: [], skippedRows: 0, readToTheEnd: true)
    }
    /// Nothing to remove.
    func remove(_ file: DamagedUIFile, consent: DestructiveConsent) async throws(DamagedStateFailure) {}
}

/// A draft restorer that restores everything.
struct EagerDraftRestorer: DraftRestoring {
    /// Restores.
    func restore(_ draft: SalvagedDraft) async -> DraftRestoreOutcome { .restored }
}

/// Every form hosted in a view controller renders at a size, in every screen the tests can reach without a window
/// server, so a view body that cannot render (a crash, an empty layout) fails here and not in the owner's hands. The
/// accessibility labels of the controls are checked by lint L14 on the sources; the live accessibility audit is the
/// optional `swiftUIFormsPassAccessibilityAudit` of ES-S7.
@MainActor
struct FormHostingTests {
    /// The size a hosted form asks for after layout.
    private static func fittingSize(_ controller: NSViewController) -> CGSize {
        let view = controller.view
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        view.layoutSubtreeIfNeeded()
        return view.fittingSize
    }

    /// A room of the scenarios.
    private static let room = try! RoomId("!lobby:example.org")

    /// Whether `size` is a real size.
    private static func isRendered(_ size: CGSize) -> Bool {
        size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite
    }

    /// Every sheet of the sign-in family renders in its first screen and in the methods screen.
    @Test func authenticationFormsRender() throws {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let completion = ScriptedAccountCompletion(.failure(.identifiers))
        let signIn = SignInModel(backend: backend, accounts: completion, deviceName: nil, time: ManualTimeSource().timeSource)
        let stages = UIAStageModel()
        let registration = RegistrationModel(backend: backend, accounts: completion, homeserver: AuthFixtures.homeserver, stages: stages, deviceName: nil)
        let options = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
        let reauth = ReauthenticationModel(backend: ScriptedReauthBackend { .deviceReplaced }, options: options)

        // Act
        let sizes = [
            Self.fittingSize(FormHosting.signIn(signIn)), Self.fittingSize(FormHosting.registration(registration)),
            Self.fittingSize(FormHosting.reauthentication(reauth)), Self.fittingSize(FormHosting.authenticationStage(stages)),
        ]

        // Assert
        #expect(sizes[0...2].allSatisfy(Self.isRendered))
    }

    /// The banner, the quit sheet and the settings panes render.
    @Test(.timeLimit(.minutes(1))) func bannerQuitSheetAndSettingsPanesRender() async throws {
        // Arrange
        let actions = RecordingBannerActions()
        let banners = HealthBannerModel(time: ManualTimeSource().timeSource)
        banners.update(BannerFacts(session: .softLoggedOut, delivery: .healthy, connectivity: .online, identity: .verified, now: .now))
        let concern = QuitConcern(
            account: try AccountKey("0123456789abcdef0123456789abcdef"), name: "@ada:example.org", state: .onlyWhileOpen(.loginItemNeedsApproval))
        let quit = try #require(await QuitSheetModel.prepare(concerns: [concern], suppression: RecordingSuppression()))
        let snapshot = NotificationSettingsSnapshot(
            effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on,
            agent: .unavailable(.loginItemNeedsApproval), groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on,
            keywords: ["fabric"], roomRules: [RoomRuleEntry(room: Self.room, name: UserText("Plans"), setting: .mute)], everythingOff: true)
        let notifications = NotificationSettingsModel(snapshot: snapshot, controller: ScriptedNotificationController { .applied }, time: ManualTimeSource().timeSource)
        let storage = StorageSettingsModel(access: EmptyDamagedStateAccess(), drafts: EagerDraftRestorer())
        let sessions = SessionsModel(manager: ScriptedDeviceManager(listing: .listed([])), stages: UIAStageModel(), time: ManualTimeSource().timeSource)
        let logs = LogExportModel(exporter: ScriptedLogExporter { .failed(.readFailed) }, time: ManualTimeSource().timeSource)
        let settings = SettingsModel(pane: .notifications)

        // Act
        let sizes = [
            Self.fittingSize(FormHosting.healthBanner(banners, actions: actions)), Self.fittingSize(FormHosting.quitSheet(quit)),
            Self.fittingSize(FormHosting.notificationSettings(notifications, actions: actions)), Self.fittingSize(FormHosting.storage(storage)),
            Self.fittingSize(FormHosting.sessions(sessions, links: nil, open: { _ in })), Self.fittingSize(FormHosting.logExport(logs, chooser: PanelFileChooser())),
            Self.fittingSize(FormHosting.settings(settings) { _ in FormHosting.storage(storage) }),
        ]

        // Assert
        #expect(sizes.allSatisfy(Self.isRendered))
    }

    /// The room forms render.
    @Test func roomFormsRender() {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let create = CreateRoomModel(creator: gateways, time: ManualTimeSource().timeSource)
        let invite = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let settings = RoomSettingsModel(
            room: Self.room, settings: RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed), editor: gateways, time: ManualTimeSource().timeSource)
        let directory = DirectoryModel(directory: gateways, time: ManualTimeSource().timeSource)
        let space = SpaceExplorerModel(space: Self.room, browser: gateways, time: ManualTimeSource().timeSource)
        let report = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)

        // Act
        let sizes = [
            Self.fittingSize(FormHosting.createRoom(create)), Self.fittingSize(FormHosting.invite(invite, close: {})),
            Self.fittingSize(FormHosting.roomSettings(settings)), Self.fittingSize(FormHosting.directory(directory)),
            Self.fittingSize(FormHosting.spaceExplorer(space)), Self.fittingSize(FormHosting.report(report, close: {})),
        ]

        // Assert
        #expect(sizes.allSatisfy(Self.isRendered))
    }
}
