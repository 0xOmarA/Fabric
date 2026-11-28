import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricPlatform
import FabricPresentation
import Foundation
import Synchronization
import FabricTestTime
import Testing

@testable import FabricUI

/// A device manager that answers as scripted and records what it was asked.
final class ScriptedDeviceManager: DeviceManaging, Sendable {
    /// What the lists answer, in order; the last one answers every later list.
    private let listings: Mutex<[DeviceListing]>
    /// What a sign-out answers; it may ask the responder first.
    private let signOutAnswer: @Sendable (any UIAResponder) async -> DeviceManagementOutcome
    /// What a rename answers.
    private let renameAnswer: @Sendable () async -> DeviceManagementOutcome
    /// What an answer to the old-sessions offer answers.
    private let offerAnswer: @Sendable () async -> DeviceManagementOutcome
    /// What the server allows.
    private let management: AccountManagementPolicy
    /// What a rename's read-back answers.
    private let reading: DeviceReading
    /// What was asked, as text, in order.
    private let log = Mutex<[String]>([])
    /// Where the first list waits, its answer already chosen (a `GET /devices` the server answered before what follows
    /// it), or `nil` when no list waits.
    private let firstListHold: Gate?

    /// A legacy server's policy: every device is signed out natively.
    static let legacy = AccountManagementPolicy(
        versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(ServerCapabilities()), authMetadata: .confirmedAbsent)

    /// A manager answering as scripted, every list with `listing`.
    convenience init(
        listing: DeviceListing, rename: @escaping @Sendable () async -> DeviceManagementOutcome = { .done },
        signOut: @escaping @Sendable (any UIAResponder) async -> DeviceManagementOutcome = { _ in .done },
        answer: @escaping @Sendable () async -> DeviceManagementOutcome = { .done }, management: AccountManagementPolicy = legacy,
        reading: DeviceReading = .unread
    ) {
        self.init(listings: [listing], rename: rename, signOut: signOut, answer: answer, management: management, reading: reading)
    }

    /// A manager answering as scripted, the lists with `listings` in order (the last one repeats), as a server whose
    /// sessions change between lists does.
    init(
        listings: [DeviceListing], rename: @escaping @Sendable () async -> DeviceManagementOutcome = { .done },
        signOut: @escaping @Sendable (any UIAResponder) async -> DeviceManagementOutcome = { _ in .done },
        answer: @escaping @Sendable () async -> DeviceManagementOutcome = { .done }, management: AccountManagementPolicy = legacy,
        reading: DeviceReading = .unread, holdingFirstList firstListHold: Gate? = nil
    ) {
        self.listings = Mutex(listings)
        self.firstListHold = firstListHold
        renameAnswer = rename
        signOutAnswer = signOut
        offerAnswer = answer
        self.management = management
        self.reading = reading
    }

    /// What the server allows.
    func policy() async -> AccountManagementPolicy {
        management
    }

    /// Reads a device back.
    func readBack(_ device: DeviceId) async -> DeviceReading {
        log.withLock { $0.append("readBack \(device.rawValue)") }
        return reading
    }

    /// What was asked so far.
    var asked: [String] {
        log.withLock { $0 }
    }

    /// Lists the sessions.
    func list() async -> DeviceListing {
        let first = log.withLock { log in
            defer { log.append("list") }
            return !log.contains("list")
        }
        let answer = listings.withLock { listings in
            listings.count > 1 ? listings.removeFirst() : listings.first ?? .failed(.internalFault)
        }
        if first, let firstListHold {
            await firstListHold.wait()
        }
        return answer
    }

    /// Renames a session.
    func rename(_ device: DeviceId, to name: String) async -> DeviceManagementOutcome {
        log.withLock { $0.append("rename \(device.rawValue) \(name)") }
        return await renameAnswer()
    }

    /// Signs sessions out.
    func signOut(_ devices: [DeviceId], responder: any UIAResponder) async -> DeviceManagementOutcome {
        log.withLock { $0.append("signOut \(devices.map(\.rawValue).joined(separator: ","))") }
        return await signOutAnswer(responder)
    }

    /// Answers the old-sessions offer.
    func answerOldSessions(_ answer: OldSessionsAnswer) async -> DeviceManagementOutcome {
        log.withLock { $0.append("answerOldSessions \(answer)") }
        return await offerAnswer()
    }
}

/// A log exporter that answers as scripted.
final class ScriptedLogExporter: LogExporting, Sendable {
    /// What an export answers.
    private let answer: @Sendable () async -> LogExportOutcome
    /// The destinations asked for.
    private let log = Mutex<[URL]>([])

    /// An exporter answering with `answer`.
    init(_ answer: @escaping @Sendable () async -> LogExportOutcome) {
        self.answer = answer
    }

    /// The destinations asked for so far.
    var destinations: [URL] {
        log.withLock { $0 }
    }

    /// Records the destination and answers.
    func export(to destination: URL) async -> LogExportOutcome {
        log.withLock { $0.append(destination) }
        return await answer()
    }
}

/// A file chooser with fixed answers.
struct FixedFileChooser: FileChoosing {
    /// The file to write, or `nil` for a cancelled panel.
    let destination: URL?
    /// The file to read, or `nil` for a cancelled panel.
    let source: URL?
    /// The picture to read, or `nil` for a cancelled panel.
    var picture: URL?

    /// The fixed destination, at once.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(destination)
    }

    /// The fixed source, at once.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(source)
    }

    /// The fixed picture, at once.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chosen(picture)
    }
}

/// Sessions, the account-management links and Export Logs.
@MainActor
struct SessionsAndLogExportTests {
    /// Two sessions: this device and another.
    nonisolated private static let sessions = [
        DeviceSession(id: try! DeviceId("THISDEVICE"), name: UserText("This Mac"), lastSeen: nil, isCurrent: true),
        DeviceSession(id: try! DeviceId("OTHERPHONE"), name: nil, lastSeen: nil, isCurrent: false),
    ]

    /// This device, another session and an old session of this Mac the server no longer lists.
    nonisolated private static let withOldSessions = sessions + [
        DeviceSession(id: try! DeviceId("OLDLAPTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false))
    ]

    /// A pane over `manager`.
    private static func model(_ manager: ScriptedDeviceManager, time: ManualTimeSource = ManualTimeSource()) -> SessionsModel {
        SessionsModel(manager: manager, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: time.timeSource)
    }

    /// The pane lists the sessions, and a failed or silent list shows a retry state.
    @Test func paneListsTheSessionsAndAFailedListShowsARetryState() async {
        // Arrange
        let good = Self.model(ScriptedDeviceManager(listing: .listed(Self.sessions)))
        let bad = Self.model(ScriptedDeviceManager(listing: .failed(.offline)))

        // Act
        good.load()
        bad.load()
        await good.settled()
        let listed = good.state
        await bad.settled()
        let failed = bad.state

        // Assert
        #expect(listed.listing == .listed(Self.sessions))
        #expect(failed.listing == .failed(.offline))
    }

    /// Renaming ends in a typed notice; a failed rename names the reason.
    @Test func renamingEndsInATypedNotice() async throws {
        // Arrange
        let device = try DeviceId("OTHERPHONE")
        let ok = ScriptedDeviceManager(listing: .listed(Self.sessions), reading: .read(name: UserText("Phone"), lastSeen: nil))
        let refused = ScriptedDeviceManager(listing: .listed(Self.sessions), rename: { .failed(.refused(.forbidden)) })
        let first = Self.model(ok)
        let second = Self.model(refused)

        // Act
        first.rename(device, to: "Phone")
        second.rename(device, to: "Phone")
        await first.settled()
        let done = first.state
        await second.settled()
        let failed = second.state

        // Assert
        #expect(done.notice == .renamed)
        #expect(failed.notice == .failed(.refused(.forbidden)))
        #expect(ok.asked == ["rename OTHERPHONE Phone", "readBack OTHERPHONE"])
        #expect(refused.asked == ["rename OTHERPHONE Phone"])
    }

    /// Signing out asks first and never offers the current session; confirming signs out and reloads.
    @Test func signOutAsksFirstNeverOffersTheCurrentSessionAndReloads() async throws {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions))
        let model = Self.model(manager)
        model.load()
        await model.settled()
        let current = Self.sessions[0].id
        let other = Self.sessions[1].id

        // Act
        model.requestSignOut(of: [current])
        let onlyCurrent = model.state.activity
        model.requestSignOut(of: [current, other])
        let asked = model.state.activity
        model.cancelSignOut()
        let declined = model.state.activity
        model.requestSignOut(of: [other])
        model.confirmSignOut()
        await model.settled()
        let state = model.state

        // Assert
        #expect(onlyCurrent == .idle)
        #expect(asked == .confirmingSignOut([other]))
        #expect(declined == .idle)
        #expect(state.notice == .signedOut(count: 1))
        #expect(manager.asked == ["list", "signOut OTHERPHONE", "list"])
    }

    /// Cancelling the authentication prompt ends the sign-out as cancelled and changes nothing.
    @Test func cancellingTheAuthenticationPromptEndsTheSignOutAsCancelled() async {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let manager = ScriptedDeviceManager(
            listing: .listed(Self.sessions),
            signOut: { responder in
                if case .cancel = await responder.respond(to: stage) {
                    return .cancelledByUser
                }
                return .done
            })
        let model = Self.model(manager)
        model.load()
        await model.settled()
        model.requestSignOut(of: [Self.sessions[1].id])
        model.confirmSignOut()
        await model.awaitAsking(model.stages)
        let asked = model.stages.state

        // Act
        model.stages.cancel()
        await model.settled()
        let state = model.state

        // Assert
        #expect(asked == .asking(stage))
        #expect(state.notice == .cancelled)
        #expect(state.activity == .idle)
    }

    /// The sign-out question names the device as its row does, its name and its ID (third audit SE5), so the person
    /// confirms the device they meant; an unnamed one is "Unnamed session".
    @Test func signOutQuestionNamesTheDevice() throws {
        // Arrange
        let named = DeviceSession(id: try DeviceId("WORKMAC"), name: UserText("Work Mac"), lastSeen: nil, isCurrent: false)
        let unnamed = DeviceSession(id: try DeviceId("OLDPAD"), name: nil, lastSeen: nil, isCurrent: false)

        // Act
        let one = SessionsCopy.signOutWarning([named.id], in: [named, unnamed])
        let other = SessionsCopy.signOutWarning([unnamed.id], in: [named, unnamed])
        let two = SessionsCopy.signOutWarning([named.id, unnamed.id], in: [named, unnamed])

        // Assert
        #expect(one == "“Work Mac” (WORKMAC) will be signed out and its keys will no longer reach new messages.")
        #expect(other == "“Unnamed session” (OLDPAD) will be signed out and its keys will no longer reach new messages.")
        #expect(two == "2 sessions will be signed out and their keys will no longer reach new messages.")
    }

    /// The sign-out's limit stops while its password prompt waits for the person (the fourth audit's A5, the third's
    /// SE4): a prompt left up five times the limit still takes the answer, with no line saying the sign-out is slow or may
    /// still go through.
    @Test func signOutsLimitWaitsWhileThePromptIsUp() async throws {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let time = ManualTimeSource()
        let manager = ScriptedDeviceManager(
            listing: .listed(Self.sessions),
            signOut: { responder in
                guard case .password = await responder.respond(to: stage) else {
                    return .cancelledByUser
                }
                return .done
            })
        let model = Self.model(manager, time: time)
        model.load()
        await model.settled()
        model.requestSignOut(of: [Self.sessions[1].id])
        model.confirmSignOut()
        await model.awaitAsking(model.stages)
        await time.settle()

        // Act
        await time.advance(by: SessionsModel.limit * 5)
        let whilePrompting = (model.state.activity, model.state.notice, model.stages.state)
        model.stages.submitPassword("correct horse")
        await model.settled()

        // Assert
        #expect(whilePrompting.0 == .signingOut([Self.sessions[1].id]))
        #expect(whilePrompting.1 == nil)
        #expect(whilePrompting.2 == .asking(stage))
        #expect(model.state.notice == .signedOut(count: 1))
    }

    /// A sign-out whose server has not answered at the limit goes on (the fourth audit's A5): the pane says it still
    /// waits, never "It may still go through", and the server's later answer still ends it; nothing is left behind.
    @Test func aSignOutPastItsLimitGoesOnAndSaysSo() async throws {
        // Arrange
        let server = Gate()
        let time = ManualTimeSource()
        let manager = ScriptedDeviceManager(
            listing: .listed(Self.sessions),
            signOut: { _ in
                await server.wait()
                return .done
            })
        let model = Self.model(manager, time: time)
        model.load()
        await model.settled()
        model.requestSignOut(of: [Self.sessions[1].id])
        model.confirmSignOut()
        await model.awaitHeld(at: server)
        await time.settle()

        // Act
        await time.advance(by: SessionsModel.limit - .seconds(1))
        let beforeLimit = model.state.notice
        await time.advance(by: .seconds(1))
        let atLimit = (model.state.activity, model.state.notice)
        server.open()
        await model.settled()

        // Assert
        #expect(beforeLimit == nil)
        #expect(atLimit.0 == .signingOut([Self.sessions[1].id]))
        #expect(atLimit.1 == .signOutStillWaiting)
        #expect(model.state.notice == .signedOut(count: 1))
        #expect(model.state.activity == .idle)
        #expect(time.sleeperCount == 0)
    }

    /// A silent rename ends as timed out at the limit.
    @Test func silentRenameTimesOut() async throws {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        let manager = ScriptedDeviceManager(
            listing: .listed(Self.sessions),
            rename: {
                await release.wait()
                return .done
            })
        let model = Self.model(manager, time: time)
        model.rename(Self.sessions[1].id, to: "Phone")
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: SessionsModel.limit - .seconds(1))
        let beforeLimit = model.state.notice
        await time.advance(by: .seconds(1))
        let state = model.state
        release.open()
        await model.settled()

        // Assert
        #expect(beforeLimit == nil)
        #expect(state.notice == .timedOut)
        #expect(state.activity == .idle)
        #expect(model.state == state)
        #expect(manager.asked == ["rename OTHERPHONE Phone", "readBack OTHERPHONE"])
        #expect(time.sleeperCount == 0)
    }

    /// An OAuth server's account page listing `actions` at `https://auth.example.org/account`, or none (`page` false).
    nonisolated private static func oauth(_ actions: [AccountManagementAction], page: Bool = true) throws -> AccountManagementPolicy {
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: page ? "https://auth.example.org/account" : nil,
            accountManagementActionsSupported: actions)
        return AccountManagementPolicy(versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(ServerCapabilities()), authMetadata: .known(metadata))
    }

    /// On an OAuth server another device's sign-out is the account page's `org.matrix.device_delete` link with its ID,
    /// and asking the pane to sign it out anyway asks nothing and signs nothing out (`device_management.yaml`).
    @Test func oauthAccountNeverDeletesDevicesNatively() async throws {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions), management: try Self.oauth([.devicesList, .deviceDelete]))
        let model = Self.model(manager)
        model.load()
        await model.settled()
        let other = Self.sessions[1].id

        // Act
        let route = model.signOutRoute(for: other)
        model.requestSignOut(of: [other])
        let state = model.state

        // Assert
        let link = DevicePageLink(
            action: .signOut, url: try #require(URL(string: "https://auth.example.org/account?action=org.matrix.device_delete&device_id=OTHERPHONE")))
        #expect(route == .accountPage(link))
        #expect(state.activity == .idle)
        #expect(state.notice == .signOutNotOffered(.accountPage(link)))
        #expect(manager.asked == ["list"])
    }

    /// An OAuth server without an account page offers no sign-out of another device, and asking for one signs nothing out.
    @Test func oauthAccountWithoutAccountPageWithholdsSignOut() async throws {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions), management: try Self.oauth([.deviceDelete], page: false))
        let model = Self.model(manager)
        model.load()
        await model.settled()
        let other = Self.sessions[1].id

        // Act
        let route = model.signOutRoute(for: other)
        model.requestSignOut(of: [other])
        let notice = model.state.notice

        // Assert
        #expect(route == .unavailable(.noAccountManagementPage))
        #expect(notice == .signOutNotOffered(.unavailable(.noAccountManagementPage)))
        #expect(manager.asked == ["list"])
    }

    /// While the server's kind is not known (its `/auth_metadata` could not be read), signing another device out is held:
    /// nothing is asked or sent.
    @Test func signOutIsHeldWhileTheServerKindIsUnknown() async {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions), management: .unknown)
        let model = Self.model(manager)
        model.load()
        await model.settled()
        let other = Self.sessions[1].id

        // Act
        let route = model.signOutRoute(for: other)
        model.requestSignOut(of: [other])
        let state = model.state

        // Assert
        #expect(route == .unknown)
        #expect(state.activity == .idle)
        #expect(state.notice == .signOutNotOffered(.unknown))
        #expect(manager.asked == ["list"])
    }

    /// On an OAuth server the list and rename stay native (`device_management.md`): both sessions are listed and a rename
    /// goes to the manager, read back and noticed as renamed.
    @Test func oauthAccountKeepsTheListAndRename() async throws {
        // Arrange
        let shown = Self.sessions[1]
        let manager = ScriptedDeviceManager(
            listing: .listed(Self.sessions), management: try Self.oauth([.deviceDelete]), reading: .read(name: shown.name, lastSeen: shown.lastSeen))
        let model = Self.model(manager)
        model.load()
        await model.settled()

        // Act
        model.rename(Self.sessions[1].id, to: "Phone")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state.listing == .listed(Self.sessions))
        #expect(state.notice == .renamed)
        #expect(manager.asked == ["list", "rename OTHERPHONE Phone", "readBack OTHERPHONE"])
    }

    /// After a rename the row shows the name the server reads back (it may normalise the name), not the typed one; a
    /// read-back that fails keeps the row as the list showed it.
    /// A read-back that fails says so and reads the list once more, without renaming again (C-331).
    @Test func renameShowsTheNameTheServerReadsBack() async throws {
        // Arrange
        let read = ScriptedDeviceManager(listing: .listed(Self.sessions), reading: .read(name: UserText("Ada's Phone"), lastSeen: nil))
        let unread = ScriptedDeviceManager(listing: .listed(Self.sessions), reading: .unread)
        let readModel = Self.model(read)
        let unreadModel = Self.model(unread)
        readModel.load()
        unreadModel.load()
        await readModel.settled()
        await unreadModel.settled()

        // Act
        readModel.rename(Self.sessions[1].id, to: "Phone")
        unreadModel.rename(Self.sessions[1].id, to: "Phone")
        await readModel.settled()
        await unreadModel.settled()

        // Assert
        guard case .listed(let shown) = readModel.state.listing, case .listed(let kept) = unreadModel.state.listing else {
            Issue.record("the lists were not shown")
            return
        }
        #expect(shown[1].name == UserText("Ada's Phone"))
        #expect(kept[1].name == nil)
        #expect(readModel.state.notice == .renamed)
        #expect(unreadModel.state.notice == .renamedNotReadBack)
        #expect(read.asked.filter { $0 == "list" }.count == 1)
        #expect(unread.asked.filter { $0 == "list" }.count == 2 && unread.asked.filter { $0.hasPrefix("rename") }.count == 1)
    }

    /// A rename keeps the device's seal (3.14.13): the row read back shows the new name and is still verified.
    @Test func renameKeepsTheSeal() async throws {
        // Arrange
        let sessions = Self.sessions.map { $0.verified(true) }
        let manager = ScriptedDeviceManager(listing: .listed(sessions), reading: .read(name: UserText("Ada's Phone"), lastSeen: nil))
        let model = Self.model(manager)
        model.load()
        await model.settled()

        // Act
        model.rename(sessions[1].id, to: "Phone")
        await model.settled()

        // Assert
        guard case .listed(let shown) = model.state.listing else {
            Issue.record("the list was not shown")
            return
        }
        #expect(shown[1].name == UserText("Ada's Phone"))
        #expect(shown[1].isVerified)
    }

    /// A rename that ends while a load is out (audit once-and-order-2, G5-3): the load's list was read before the rename and
    /// lands after its read-back. The pane asks for the list again, so the name the server read back stays, beside
    /// "renamed", and the older list is never shown.
    @Test func aRenameThatEndsDuringALoadIsNotUndoneByTheOlderList() async throws {
        // Arrange
        let renamed = [Self.sessions[0], DeviceSession(id: Self.sessions[1].id, name: UserText("Phone"), lastSeen: nil, isCurrent: false)]
        let hold = Gate()
        let manager = ScriptedDeviceManager(
            listings: [.listed(Self.sessions), .listed(renamed)], reading: .read(name: UserText("Phone"), lastSeen: nil), holdingFirstList: hold)
        let model = Self.model(manager)
        model.load()
        await model.awaitHeld(at: hold)

        // Act
        model.rename(Self.sessions[1].id, to: "Phone")
        await model.awaitArrival(
            {
                while model.state.notice != .renamed {
                    await model.change(from: model.state)
                }
            }, "the rename ended")
        hold.open()
        await model.settled()

        // Assert
        #expect(model.state.listing == .listed(renamed))
        #expect(model.state.notice == .renamed)
        #expect(model.state.activity == .idle)
        #expect(manager.asked == ["list", "rename OTHERPHONE Phone", "readBack OTHERPHONE", "list"])
    }

    /// The list offers an old session of this Mac the server no longer lists, beside an ordinary one. Signing the old one out
    /// answers the offer `removed` once the sign-out succeeded, and the list loaded right after (whose owner has not
    /// imported the answer yet, so `DeviceManaging` still marks the device) no longer shows it.
    @Test func signingTheOldSessionOutAnswersTheOfferRemovedAndTheListDropsIt() async throws {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.withOldSessions))
        let model = Self.model(manager)
        model.load()
        await model.settled()

        // Act
        model.requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        model.confirmSignOut()
        await model.settled()
        let state = model.state

        // Assert
        #expect(state.notice == .signedOut(count: 1))
        #expect(manager.asked == ["list", "signOut OLDLAPTOP", "answerOldSessions removed", "list"])
        #expect(state.listing == .listed([Self.withOldSessions[0], Self.withOldSessions[1]]))
    }

    /// A sign-out that leaves an old session of this Mac offered (an ordinary session's, or one of two old ones'), and a
    /// sign-out of the old session that fails, answer nothing: the offer stays open and the list still marks the old
    /// sessions.
    @Test func aSignOutThatLeavesAnOldSessionOrFailsAnswersNothing() async throws {
        // Arrange
        let twoOld = Self.withOldSessions + [DeviceSession(id: try DeviceId("OLDDESKTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true))]
        let ordinary = ScriptedDeviceManager(listing: .listed(Self.withOldSessions))
        let partial = ScriptedDeviceManager(listing: .listed(twoOld))
        let failing = ScriptedDeviceManager(listing: .listed(Self.withOldSessions), signOut: { _ in .failed(.offline) })
        let models = [Self.model(ordinary), Self.model(partial), Self.model(failing)]
        for model in models {
            model.load()
            await model.settled()
        }

        // Act
        models[0].requestSignOut(of: [try DeviceId("OTHERPHONE")])
        models[1].requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        models[2].requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        var states: [SessionsState] = []
        for model in models {
            model.confirmSignOut()
            await model.settled()
            states.append(model.state)
        }

        // Assert
        #expect(ordinary.asked == ["list", "signOut OTHERPHONE", "list"])
        #expect(partial.asked == ["list", "signOut OLDLAPTOP", "list"])
        #expect(failing.asked == ["list", "signOut OLDLAPTOP", "list"])
        #expect(states.map(\.listing) == [.listed(Self.withOldSessions), .listed(twoOld), .listed(Self.withOldSessions)])
        #expect(states[2].notice == .failed(.offline))
    }

    /// Two old sessions of this Mac the server still lists, removed one by one as the pane offers them (one sign-out per
    /// row). The first sign-out leaves the other listed and answers nothing; the list after it still offers the first, now
    /// as one the server no longer lists (the offer is still open). The second sign-out leaves none the server lists, so it
    /// answers the offer `removed`, and the list after it shows neither.
    @Test func removingTwoOldSessionsOneByOneAnswersTheOfferRemovedWithTheLast() async throws {
        // Arrange
        let laptop = try DeviceId("OLDLAPTOP")
        let desktop = try DeviceId("OLDDESKTOP")
        let bothListed = Self.sessions + [
            DeviceSession(id: laptop, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true)),
            DeviceSession(id: desktop, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true)),
        ]
        let laptopGone = Self.sessions + [
            DeviceSession(id: desktop, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true)),
            DeviceSession(id: laptop, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false)),
        ]
        let bothGone = Self.sessions + [
            DeviceSession(id: laptop, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false)),
            DeviceSession(id: desktop, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false)),
        ]
        let manager = ScriptedDeviceManager(listings: [.listed(bothListed), .listed(laptopGone), .listed(bothGone)])
        let model = Self.model(manager)
        model.load()
        await model.settled()

        // Act
        model.requestSignOut(of: [laptop])
        model.confirmSignOut()
        await model.settled()
        let first = model.state
        model.requestSignOut(of: [desktop])
        model.confirmSignOut()
        await model.settled()
        let second = model.state

        // Assert
        #expect(first.listing == .listed(laptopGone))
        #expect(manager.asked == ["list", "signOut OLDLAPTOP", "list", "signOut OLDDESKTOP", "answerOldSessions removed", "list"])
        #expect(second.notice == .signedOut(count: 1))
        #expect(second.listing == .listed(Self.sessions))
    }

    /// Not Now answers the offer `declined`: the old session the server still lists shows as an ordinary session, the one
    /// it no longer lists is left out, and the pane says the old sessions are kept; a failed answer leaves them offered.
    @Test func notNowAnswersTheOfferDeclinedAndStopsMarkingTheOldSessions() async throws {
        // Arrange
        let listedOld = DeviceSession(id: try DeviceId("OLDDESKTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true))
        let manager = ScriptedDeviceManager(listing: .listed(Self.withOldSessions + [listedOld]))
        let refused = ScriptedDeviceManager(listing: .listed(Self.withOldSessions), answer: { .failed(.internalFault) })
        let model = Self.model(manager)
        let failing = Self.model(refused)
        for each in [model, failing] {
            each.load()
            await each.settled()
        }

        // Act
        model.declineOldSessions()
        failing.declineOldSessions()
        await model.settled()
        let declined = model.state
        await failing.settled()
        let kept = failing.state
        model.load()
        await model.settled()
        let reloaded = model.state

        // Assert
        let ordinary = DeviceSession(id: listedOld.id, name: nil, lastSeen: nil, isCurrent: false, origin: .listed)
        #expect(manager.asked == ["list", "answerOldSessions declined", "list"])
        #expect(declined.notice == .oldSessionsKept)
        #expect(declined.listing == .listed([Self.withOldSessions[0], Self.withOldSessions[1], ordinary]))
        #expect(reloaded.listing == declined.listing)
        #expect(kept.notice == .failed(.internalFault))
        #expect(kept.listing == .listed(Self.withOldSessions))
    }

    /// Not Now does nothing while the list offers no old session.
    @Test func notNowWithoutOldSessionsDoesNothing() async {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions))
        let model = Self.model(manager)
        model.load()
        await model.settled()

        // Act
        model.declineOldSessions()
        let state = model.state

        // Assert
        #expect(state.activity == .idle)
        #expect(manager.asked == ["list"])
    }

    /// Export Logs writes where the user chose and ends with the summary; a cancelled panel starts nothing.
    @Test func exportWritesWhereTheUserChoseAndACancelledPanelStartsNothing() async {
        // Arrange
        let target = URL(filePath: "/logs.txt")
        let exporter = ScriptedLogExporter { .written(LogExportSummary(scope: .thisProcess, entries: 42)) }
        let model = LogExportModel(exporter: exporter, time: ManualTimeSource().timeSource)

        // Act
        model.begin(chooser: FixedFileChooser(destination: nil, source: nil), on: nil)
        let cancelled = model.state
        model.begin(chooser: FixedFileChooser(destination: target, source: nil), on: nil)
        await model.settled()
        let state = model.state
        model.dismiss()

        // Assert
        #expect(cancelled == .idle)
        #expect(state == .finished(target, .written(LogExportSummary(scope: .thisProcess, entries: 42))))
        #expect(exporter.destinations == [target])
        #expect(model.state == .idle)
    }

    /// The form follows how much of the log the export has read (V1N-14: a long read showed one still line for
    /// minutes): no share until the read reports, then the share it reported, read on the form's own clock, and the
    /// typed result when it ends.
    @Test func theFormFollowsHowMuchOfTheLogIsRead() async {
        // Arrange
        let target = URL(filePath: "/logs.txt")
        let reported = Gate()
        let release = Gate()
        let time = ManualTimeSource()
        let start = Date(timeIntervalSince1970: 0)
        let exporter = ScriptedLogExporter {
            await reported.wait()
            LogExportReach.current?.reached(start.addingTimeInterval(40), from: start, to: start.addingTimeInterval(100))
            await release.wait()
            return .written(LogExportSummary(scope: .allProcesses, entries: 3))
        }
        let model = LogExportModel(exporter: exporter, time: time.timeSource)
        model.begin(chooser: FixedFileChooser(destination: target, source: nil), on: nil)
        await model.awaitHeld(at: reported)
        await time.settle()

        // Act
        await time.advance(by: LogExportModel.readingStep)
        await time.settle()
        let before = model.state
        reported.open()
        await model.awaitHeld(at: release)
        await time.advance(by: LogExportModel.readingStep)
        await time.settle()
        let after = model.state
        release.open()
        await model.settled()

        // Assert
        #expect(before == .exporting(target, share: nil))
        #expect(after == .exporting(target, share: 0.4))
        #expect(model.state == .finished(target, .written(LogExportSummary(scope: .allProcesses, entries: 3))))
    }

    /// A failed export names the error, and a silent one times out at the limit.
    @Test func failedAndSilentExportsEndTyped() async {
        // Arrange
        let target = URL(filePath: "/logs.txt")
        let release = Gate()
        let time = ManualTimeSource()
        let failing = LogExportModel(exporter: ScriptedLogExporter { .failed(.destinationUnwritable) }, time: ManualTimeSource().timeSource)
        let exporter = ScriptedLogExporter {
            await release.wait()
            return .written(LogExportSummary(scope: .thisProcess, entries: 0))
        }
        let silent = LogExportModel(exporter: exporter, time: time.timeSource)
        failing.begin(chooser: FixedFileChooser(destination: target, source: nil), on: nil)
        silent.begin(chooser: FixedFileChooser(destination: target, source: nil), on: nil)
        await silent.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: LogExportModel.limit)
        await failing.settled()
        let failed = failing.state
        let timedOut = silent.state
        release.open()
        await silent.settled()

        // Assert
        #expect(failed == .finished(target, .failed(.destinationUnwritable)))
        #expect(timedOut == .finished(target, .timedOut))
        #expect(silent.state == timedOut)
        #expect(silent.discardedResults == 1)
        #expect(time.sleeperCount == 0)
    }
}
