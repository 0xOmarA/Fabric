import FabricAPI
import FabricAccount
import FabricCore
import FabricPlatform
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
    /// What was asked, as text, in order.
    private let log = Mutex<[String]>([])

    /// A manager answering as scripted, every list with `listing`.
    convenience init(
        listing: DeviceListing, rename: @escaping @Sendable () async -> DeviceManagementOutcome = { .done },
        signOut: @escaping @Sendable (any UIAResponder) async -> DeviceManagementOutcome = { _ in .done },
        answer: @escaping @Sendable () async -> DeviceManagementOutcome = { .done }
    ) {
        self.init(listings: [listing], rename: rename, signOut: signOut, answer: answer)
    }

    /// A manager answering as scripted, the lists with `listings` in order (the last one repeats), as a server whose
    /// sessions change between lists does.
    init(
        listings: [DeviceListing], rename: @escaping @Sendable () async -> DeviceManagementOutcome = { .done },
        signOut: @escaping @Sendable (any UIAResponder) async -> DeviceManagementOutcome = { _ in .done },
        answer: @escaping @Sendable () async -> DeviceManagementOutcome = { .done }
    ) {
        self.listings = Mutex(listings)
        renameAnswer = rename
        signOutAnswer = signOut
        offerAnswer = answer
    }

    /// What was asked so far.
    var asked: [String] {
        log.withLock { $0 }
    }

    /// Returns once `count` calls arrived.
    func waitForCalls(_ count: Int) async {
        await yieldUntil { asked.count >= count }
    }

    /// Lists the sessions.
    func list() async -> DeviceListing {
        log.withLock { $0.append("list") }
        return listings.withLock { listings in
            listings.count > 1 ? listings.removeFirst() : listings.first ?? .failed(.internalFault)
        }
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

    /// The fixed destination.
    func chooseExportDestination(suggestedName: String) -> URL? {
        destination
    }

    /// The fixed source.
    func chooseImportSource() -> URL? {
        source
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
        SessionsModel(manager: manager, stages: UIAStageModel(), time: time.timeSource)
    }

    /// The pane lists the sessions, and a failed or silent list shows a retry state.
    @Test(.timeLimit(.minutes(1))) func paneListsTheSessionsAndAFailedListShowsARetryState() async {
        // Arrange
        let good = Self.model(ScriptedDeviceManager(listing: .listed(Self.sessions)))
        let bad = Self.model(ScriptedDeviceManager(listing: .failed(.offline)))

        // Act
        good.load()
        bad.load()
        let listed = await awaitState(of: good) { $0.listing != .loading }
        let failed = await awaitState(of: bad) { $0.listing != .loading }

        // Assert
        #expect(listed.listing == .listed(Self.sessions))
        #expect(failed.listing == .failed(.offline))
    }

    /// Renaming ends in a typed notice; a failed rename names the reason.
    @Test(.timeLimit(.minutes(1))) func renamingEndsInATypedNotice() async throws {
        // Arrange
        let device = try DeviceId("OTHERPHONE")
        let ok = ScriptedDeviceManager(listing: .listed(Self.sessions))
        let refused = ScriptedDeviceManager(listing: .listed(Self.sessions), rename: { .failed(.refused(.forbidden)) })
        let first = Self.model(ok)
        let second = Self.model(refused)

        // Act
        first.rename(device, to: "Phone")
        second.rename(device, to: "Phone")
        let done = await awaitState(of: first) { $0.notice != nil }
        let failed = await awaitState(of: second) { $0.notice != nil }

        // Assert
        #expect(done.notice == .renamed)
        #expect(failed.notice == .failed(.refused(.forbidden)))
        #expect(ok.asked == ["rename OTHERPHONE Phone"])
    }

    /// Signing out asks first and never offers the current session; confirming signs out and reloads.
    @Test(.timeLimit(.minutes(1))) func signOutAsksFirstNeverOffersTheCurrentSessionAndReloads() async throws {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions))
        let model = Self.model(manager)
        model.load()
        _ = await awaitState(of: model) { $0.listing != .loading }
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
        let state = await awaitState(of: model) { $0.notice == .signedOut(count: 1) && manager.asked.filter { $0 == "list" }.count == 2 }

        // Assert
        #expect(onlyCurrent == .idle)
        #expect(asked == .confirmingSignOut([other]))
        #expect(declined == .idle)
        #expect(state.notice == .signedOut(count: 1))
        #expect(manager.asked == ["list", "signOut OTHERPHONE", "list"])
    }

    /// Cancelling the authentication prompt ends the sign-out as cancelled and changes nothing.
    @Test(.timeLimit(.minutes(1))) func cancellingTheAuthenticationPromptEndsTheSignOutAsCancelled() async {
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
        _ = await awaitState(of: model) { $0.listing != .loading }
        model.requestSignOut(of: [Self.sessions[1].id])
        model.confirmSignOut()
        _ = await awaitState(of: model.stages) { $0 == .asking(stage) }

        // Act
        model.stages.cancel()
        let state = await awaitState(of: model) { $0.notice != nil }

        // Assert
        #expect(state.notice == .cancelled)
        #expect(state.activity == .idle)
    }

    /// A silent rename ends as timed out at the limit.
    @Test(.timeLimit(.minutes(1))) func silentRenameTimesOut() async throws {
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
        await manager.waitForCalls(1)
        await time.clock(of: .continuous).sleepers(atLeast: 1)

        // Act
        await time.advance(by: SessionsModel.limit)
        let state = await awaitState(of: model) { $0.notice != nil }
        await release.open()

        // Assert
        #expect(state.notice == .timedOut)
        #expect(state.activity == .idle)
    }

    /// The links carry the action and the device, only for actions the server lists, and fall back to the page itself.
    @Test func linksCarryTheActionAndDeviceOnlyForListedActions() throws {
        // Arrange
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: "https://auth.example.org/account?lang=en",
            accountManagementActionsSupported: [.devicesList, .deviceDelete])
        let links = try #require(AccountManagementLinks(metadata))
        let device = try DeviceId("OTHERPHONE")

        // Act
        let list = links.url(for: .devicesList)
        let delete = links.url(for: .deviceDelete, device: device)
        let unlisted = links.url(for: .profile)

        // Assert
        #expect(list.absoluteString == "https://auth.example.org/account?lang=en&action=org.matrix.devices_list")
        #expect(delete.absoluteString == "https://auth.example.org/account?lang=en&action=org.matrix.device_delete&device_id=OTHERPHONE")
        #expect(unlisted.absoluteString == "https://auth.example.org/account?lang=en")
    }

    /// A server that publishes no usable account page has no links.
    @Test func serverWithoutAnAccountPageHasNoLinks() throws {
        // Arrange
        func metadata(_ uri: String?) throws -> AuthServerMetadata {
            AuthServerMetadata(
                issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
                tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: uri)
        }

        // Act
        let none = AccountManagementLinks(try metadata(nil))
        let script = AccountManagementLinks(try metadata("javascript:alert(1)"))

        // Assert
        #expect(none == nil)
        #expect(script == nil)
    }

    /// The list offers an old session of this Mac the server no longer lists, beside an ordinary one. Signing the old one out
    /// answers the offer `removed` once the sign-out succeeded, and the list loaded right after (whose owner has not
    /// imported the answer yet, so `DeviceManaging` still marks the device) no longer shows it.
    @Test(.timeLimit(.minutes(1))) func signingTheOldSessionOutAnswersTheOfferRemovedAndTheListDropsIt() async throws {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.withOldSessions))
        let model = Self.model(manager)
        model.load()
        _ = await awaitState(of: model) { $0.listing != .loading }

        // Act
        model.requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        model.confirmSignOut()
        let state = await awaitState(of: model) { $0.notice != nil && $0.listing != .loading }

        // Assert
        #expect(state.notice == .signedOut(count: 1))
        #expect(manager.asked == ["list", "signOut OLDLAPTOP", "answerOldSessions removed", "list"])
        #expect(state.listing == .listed([Self.withOldSessions[0], Self.withOldSessions[1]]))
    }

    /// A sign-out that leaves an old session of this Mac offered (an ordinary session's, or one of two old ones'), and a
    /// sign-out of the old session that fails, answer nothing: the offer stays open and the list still marks the old
    /// sessions.
    @Test(.timeLimit(.minutes(1))) func aSignOutThatLeavesAnOldSessionOrFailsAnswersNothing() async throws {
        // Arrange
        let twoOld = Self.withOldSessions + [DeviceSession(id: try DeviceId("OLDDESKTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true))]
        let ordinary = ScriptedDeviceManager(listing: .listed(Self.withOldSessions))
        let partial = ScriptedDeviceManager(listing: .listed(twoOld))
        let failing = ScriptedDeviceManager(listing: .listed(Self.withOldSessions), signOut: { _ in .failed(.offline) })
        let models = [Self.model(ordinary), Self.model(partial), Self.model(failing)]
        for model in models {
            model.load()
            _ = await awaitState(of: model) { $0.listing != .loading }
        }

        // Act
        models[0].requestSignOut(of: [try DeviceId("OTHERPHONE")])
        models[1].requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        models[2].requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        var states: [SessionsState] = []
        for model in models {
            model.confirmSignOut()
            states.append(await awaitState(of: model) { $0.notice != nil && $0.listing != .loading })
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
    @Test(.timeLimit(.minutes(1))) func removingTwoOldSessionsOneByOneAnswersTheOfferRemovedWithTheLast() async throws {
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
        _ = await awaitState(of: model) { $0.listing != .loading }

        // Act
        model.requestSignOut(of: [laptop])
        model.confirmSignOut()
        let first = await awaitState(of: model) { $0.notice != nil && $0.listing != .loading }
        model.requestSignOut(of: [desktop])
        model.confirmSignOut()
        let second = await awaitState(of: model) { $0.notice != nil && $0.listing != .loading && $0.listing != first.listing }

        // Assert
        #expect(first.listing == .listed(laptopGone))
        #expect(manager.asked == ["list", "signOut OLDLAPTOP", "list", "signOut OLDDESKTOP", "answerOldSessions removed", "list"])
        #expect(second.notice == .signedOut(count: 1))
        #expect(second.listing == .listed(Self.sessions))
    }

    /// Not Now answers the offer `declined`: the old session the server still lists shows as an ordinary session, the one
    /// it no longer lists is left out, and the pane says the old sessions are kept; a failed answer leaves them offered.
    @Test(.timeLimit(.minutes(1))) func notNowAnswersTheOfferDeclinedAndStopsMarkingTheOldSessions() async throws {
        // Arrange
        let listedOld = DeviceSession(id: try DeviceId("OLDDESKTOP"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true))
        let manager = ScriptedDeviceManager(listing: .listed(Self.withOldSessions + [listedOld]))
        let refused = ScriptedDeviceManager(listing: .listed(Self.withOldSessions), answer: { .failed(.internalFault) })
        let model = Self.model(manager)
        let failing = Self.model(refused)
        for each in [model, failing] {
            each.load()
            _ = await awaitState(of: each) { $0.listing != .loading }
        }

        // Act
        model.declineOldSessions()
        failing.declineOldSessions()
        let declined = await awaitState(of: model) { $0.notice != nil }
        let kept = await awaitState(of: failing) { $0.notice != nil }
        model.load()
        let reloaded = await awaitState(of: model) { $0.listing != .loading }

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
    @Test(.timeLimit(.minutes(1))) func notNowWithoutOldSessionsDoesNothing() async {
        // Arrange
        let manager = ScriptedDeviceManager(listing: .listed(Self.sessions))
        let model = Self.model(manager)
        model.load()
        _ = await awaitState(of: model) { $0.listing != .loading }

        // Act
        model.declineOldSessions()
        let state = model.state

        // Assert
        #expect(state.activity == .idle)
        #expect(manager.asked == ["list"])
    }

    /// Export Logs writes where the user chose and ends with the summary; a cancelled panel starts nothing.
    @Test(.timeLimit(.minutes(1))) func exportWritesWhereTheUserChoseAndACancelledPanelStartsNothing() async {
        // Arrange
        let target = URL(filePath: "/logs.txt")
        let exporter = ScriptedLogExporter { .written(LogExportSummary(scope: .thisProcess, entries: 42)) }
        let model = LogExportModel(exporter: exporter, time: ManualTimeSource().timeSource)

        // Act
        model.begin(chooser: FixedFileChooser(destination: nil, source: nil))
        let cancelled = model.state
        model.begin(chooser: FixedFileChooser(destination: target, source: nil))
        let state = await awaitState(of: model) { if case .finished = $0 { true } else { false } }
        model.dismiss()

        // Assert
        #expect(cancelled == .idle)
        #expect(state == .finished(target, .written(LogExportSummary(scope: .thisProcess, entries: 42))))
        #expect(exporter.destinations == [target])
        #expect(model.state == .idle)
    }

    /// A failed export names the error, and a silent one times out at the limit.
    @Test(.timeLimit(.minutes(1))) func failedAndSilentExportsEndTyped() async {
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
        failing.begin(chooser: FixedFileChooser(destination: target, source: nil))
        silent.begin(chooser: FixedFileChooser(destination: target, source: nil))
        await time.clock(of: .continuous).sleepers(atLeast: 1)
        await yieldUntil { !exporter.destinations.isEmpty }

        // Act
        await time.advance(by: LogExportModel.limit)
        let failed = await awaitState(of: failing) { if case .finished = $0 { true } else { false } }
        let timedOut = await awaitState(of: silent) { if case .finished = $0 { true } else { false } }
        await release.open()

        // Assert
        #expect(failed == .finished(target, .failed(.destinationUnwritable)))
        #expect(timedOut == .finished(target, .timedOut))
    }
}
