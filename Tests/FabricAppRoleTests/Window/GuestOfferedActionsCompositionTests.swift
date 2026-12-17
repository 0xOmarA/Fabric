import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Observation
import Testing

/// The actions a guest is offered whose production entry is the window (ES 1.4.7, EI 1.36, DC 9.10): local search, storage, the
/// local notification settings, the device list, the key file export and import, and verifying another person's
/// device. Each is performed through the component the production composition root builds for the app role
/// (`AppScene`, `OpenWindow` signed in as a guest exactly as `AccountCreation` stores one) and reaches its effect, and
/// every request the window's process sent meanwhile is on the spec's own guest list for v1.19 or needs no token
/// (`GuestAccessJudge`). The other offered actions, which the owner performs in either role, are
/// `GuestOfferedActionsTests`' (FabricRuntimeTests). Every wait is the scene's: it ends at an event or fails as soon as
/// the scene is at rest.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GuestOfferedActionsCompositionTests {
    /// The action, performed in the guest's window, reaches its effect, is offered to a guest, and sends nothing a guest
    /// may not send.
    @Test(arguments: WindowGuestAction.allCases)
    func everyOfferedGuestActionTheWindowPerformsReachesItsEffectWithGuestListedOperationsOnly(_ action: WindowGuestAction) async throws {
        let open = try await WindowGuestScene.launch(for: action)
        let offered = open.session.capabilities.current.availability(of: action.accountAction)
        let start = WindowGuestScene.requests(of: open)

        let effect = try await action.perform(in: open)
        let requests = Array(WindowGuestScene.requests(of: open).dropFirst(start.count))
        await open.close()
        let unlisted = try GuestAccessJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        #expect(offered == .offered)
        #expect(effect.reached, "\(action): \(effect.detail)")
        #expect(unlisted == [], "\(action)")
    }
}

/// An offered guest action the window performs.
enum WindowGuestAction: CaseIterable, Sendable, CustomTestStringConvertible {
    /// Edit › Search All Rooms over the local index.
    case localSearch
    case localSettings
    /// "Notifications on this Mac" in Settings › Notifications.
    case localNotificationSettings
    /// Settings › Accounts' session list.
    case listDevices
    /// Settings › Security's key export to a file.
    case exportKeys
    /// Settings › Security's key import from a file.
    case importKeys
    /// Settings › Security's verification of another person's device.
    case verifyOtherDevice

    /// The capability that offers it.
    var accountAction: AccountAction {
        switch self {
        case .localSearch: .localSearch
        case .localSettings: .localSettings
        case .localNotificationSettings: .localNotificationSettings
        case .listDevices: .listDevices
        case .exportKeys: .exportKeys
        case .importKeys: .importKeys
        case .verifyOtherDevice: .verifyOtherDevice
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }

    /// Performs the action in `open`'s window and says whether its effect was reached.
    @MainActor
    func perform(in open: OpenWindow) async throws -> WindowGuestEffect {
        switch self {
        case .localSearch:
            let pane = try #require(open.window.search)
            pane.search(for: "message")
            await open.scene.settle { if case .shown = pane.page.model.state { true } else { false } }
            let events = pane.page.cards.map(\.result.record.event)
            return WindowGuestEffect(reached: !events.isEmpty, detail: "local search found \(events)")
        case .localSettings:
            open.window.openSettings(.storage)
            let panes = try #require(open.window.settings?.panes)
            _ = panes.content(for: .storage)
            await open.scene.settle { panes.storageFigures().first { $0.account.key == open.account.key }?.used != nil }
            let used = panes.storageFigures().first { $0.account.key == open.account.key }?.used ?? 0
            return WindowGuestEffect(reached: used > 0, detail: "storage used \(used) bytes")
        case .localNotificationSettings:
            let settings = open.session.settings
            settings.startNotifications()
            await open.scene.settle { SettingsCompositionTests.notificationsRead(settings.notifications) }
            guard case .ready(let model) = settings.notifications else {
                return WindowGuestEffect(reached: false, detail: "the pane is \(settings.notifications)")
            }
            model.apply(.deviceDelivery(.off))
            await open.scene.settle { model.state.pending == nil && model.state.snapshot.deviceDelivery == .off }
            let stored = try await open.session.surface.readers.read { snapshot throws(StoreFailure) in try LedgerPreferences.read(in: snapshot).delivery }.value
            return WindowGuestEffect(reached: stored == .off, detail: "the stored delivery is \(stored)")
        case .listDevices:
            open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
            let sessions = open.session.settings.sessions
            await open.scene.settle { sessions.state.listing != .loading }
            guard case .listed(let listed) = sessions.state.listing else {
                return WindowGuestEffect(reached: false, detail: "the sessions are \(sessions.state.listing)")
            }
            return WindowGuestEffect(reached: listed.first?.isCurrent == true && listed.count == 2, detail: "listed \(listed.map(\.id))")
        case .exportKeys:
            let result = try await WindowGuestScene.run(.exportKeys(destination: try WindowGuestScene.keyFile(), passphrase: Passphrase("file-pass")), in: open)
            guard case .completed(.exported) = result else {
                return WindowGuestEffect(reached: false, detail: "the export ended \(result)")
            }
            return WindowGuestEffect(reached: true, detail: "\(result)")
        case .importKeys:
            let file = try WindowGuestScene.keyFile()
            let exported = try await WindowGuestScene.run(.exportKeys(destination: file, passphrase: Passphrase("file-pass")), in: open)
            open.session.settings.securityActions.dismiss()
            let imported = try await WindowGuestScene.run(.importKeys(source: file, passphrase: Passphrase("file-pass")), in: open)
            guard case .completed(.exported(let out, _)) = exported, case .completed(.imported(let back)) = imported else {
                return WindowGuestEffect(reached: false, detail: "the export ended \(exported), the import \(imported)")
            }
            return WindowGuestEffect(
                reached: back.imported + back.alreadyHere == out && back.refused.total == 0, detail: "exported \(out), imported \(back)")
        case .verifyOtherDevice:
            let result = try await WindowGuestScene.run(.startVerification(.user(AppScene.alice)), in: open)
            let request = RequestPattern(.put, pathPrefix: WindowGuestScene.verificationRequestPath)
            await open.scene.settle { open.scene.server.count(matching: request) > 0 }
            let sent = open.scene.server.exchanges(matching: request)
            let methods = sent.first.flatMap { exchange -> [String]? in
                guard case .parsed(let document) = exchange.request.body.json, let body = try? document.root.value() else {
                    return nil
                }
                return WindowGuestScene.requestedMethods(in: body)
            }
            guard case .completed(.verificationStarted) = result else {
                return WindowGuestEffect(reached: false, detail: "the verification ended \(result), sent \(sent.count)")
            }
            return WindowGuestEffect(reached: sent.count == 1 && methods == ["m.sas.v1"], detail: "sent \(sent.count) requests offering \(String(describing: methods))")
        }
    }
}

/// Whether an action reached its effect, and what the test saw.
struct WindowGuestEffect: Sendable {
    /// Whether it did.
    let reached: Bool
    /// What was seen.
    let detail: String
}

/// The guest window of the test: one encrypted room "Room 0" with Alice and three messages, Alice's device known to the
/// guest's store as a key query lists it (the guest shares the encrypted room with her). Five actions run on the held
/// wire with the device list and to-device sends scripted; the verification runs on the in-process homeserver, whose
/// answers carry its clock (`Date`), which a verification's deadlines are taken from (EI 1.24) and which the held wire
/// never gives: the owner's key upload and the authorisation-metadata read are answered there, and the action starts
/// once the upload's answer brought the clock; the long poll stays parked.
@MainActor
enum WindowGuestScene {
    /// The owner's key upload, whose answer is the first to carry the homeserver's clock.
    static let keyUpload = "/_matrix/client/v3/keys/upload"
    static let verificationRequestPath = "/_matrix/client/v3/sendToDevice/m.key.verification.request/"

    /// The window of a guest for `action`, owned.
    static func launch(for action: WindowGuestAction) async throws -> OpenWindow {
        let alice = try await AliceDevice.make()
        guard case .verifyOtherDevice = action else {
            let open = try await OpenWindow.launch(rooms: 1, messages: 3, access: .guest, state: [0: [SceneState.encryption]]) { scene, account in
                scene.transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: SettingsCompositionTests.devices(["OLDLAPTOP", "APPROLEDEV"]))
                scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/", status: 200, body: "{}")
                try await alice.know(in: scene, account: account.key)
            }
            await open.waitUntilOwned()
            return open
        }
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn(access: .guest)
        let room = try RoomId("!room0:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Room 0", state: [SceneState.encryption])], in: account.key)
        try await alice.know(in: scene, account: account.key)
        scene.server.answerAlways(RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/"), with: .response(.ok([:])))
        scene.server.answerAlways(
            RequestPattern(.post, Self.keyUpload), with: .response(.ok(["one_time_key_counts": ["signed_curve25519": 50]])))
        scene.server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v1/auth_metadata"),
            with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")))
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let open = OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: [room])
        await open.waitUntilOwned()
        await scene.settle { scene.server.exchanges.contains { $0.request.path == Self.keyUpload && $0.disposition != .parked } }
        return open
    }

    /// Every request the window's process sent so far: on the held wire in method order and then in the order each
    /// method's were sent, on the homeserver in arrival order.
    static func requests(of open: OpenWindow) -> [JudgedRequest] {
        switch open.scene.wire {
        case .held(let transport):
            return HTTPMethod.allCases.flatMap { method in
                zip(transport.paths(method, prefix: "/"), transport.requests(method, under: "/")).map { path, seen in
                    JudgedRequest(method: method, path: path, query: seen.query.map { QueryItem(name: $0.name, value: $0.value ?? "") })
                }
            }
        case .homeserver(let server):
            return server.exchanges.map { JudgedRequest(method: $0.request.method, path: $0.request.path, query: $0.request.query) }
        }
    }

    /// A fresh key file.
    static func keyFile() throws -> URL {
        try TestScratch.newFolder(named: "keys").appending(path: "fabric-keys.txt")
    }

    /// Runs `action` through Settings › Security's action model (confirming it when it asks) and returns its result once
    /// it finished.
    static func run(_ action: SecurityAction, in open: OpenWindow) async throws -> SecurityResult {
        let actions = open.session.settings.securityActions
        actions.begin(action)
        if case .confirming = actions.state {
            actions.confirm()
        }
        await open.scene.settle { if case .finished = actions.state { true } else { false } }
        guard case .finished(_, let result) = actions.state else {
            throw WindowGuestSceneError.notFinished("\(actions.state), waiting \(waiting(in: open))")
        }
        return result
    }

    /// The requests the wire holds now, as `METHOD path`.
    static func waiting(in open: OpenWindow) -> [String] {
        switch open.scene.wire {
        case .held(let transport): transport.heldKeys
        case .homeserver(let server): server.exchanges.filter { $0.disposition == .parked }.map { "\($0.request.method.rawValue) \($0.request.path)" }
        }
    }

    /// The methods a to-device verification request offers Alice's device.
    static func requestedMethods(in body: JSONValue) -> [String]? {
        guard case .object(let messages) = body.field("messages")?.field(AppScene.alice.rawValue) ?? .null,
            let content = messages.members.first?.value, case .array(let methods) = content.field("methods") ?? .null
        else {
            return nil
        }
        return methods.compactMap(\.textValue)
    }
}

/// Alice's device as an in-process peer publishes it: its signed device keys, as a `/keys/query` answer lists them.
struct AliceDevice: Sendable {
    /// The `/keys/query` answer listing the device.
    let queryAnswer: JSONValue

    /// Writes into `account`'s store, as the device query's recording transaction does (EI 1.14), that Alice is tracked
    /// and the answer lists her device.
    func know(in scene: AppScene, account: AccountKey) async throws {
        let result = try DeviceKeysQueryResult(json: try JSONDocument.parse(queryAnswer.encoded()).root)
        try await scene.writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            _ = try TrackedUserStore.track(AppScene.alice, nid: try txn.intern(AppScene.alice), in: &txn)
            _ = try DeviceQueryApplication.apply(result, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
        }
    }

    /// Alice's device on a model of `fabric.test`, its keys uploaded.
    static func make() async throws -> AliceDevice {
        let server = MemoryHomeserver(time: ManualTimeSource())
        let model = ServerModel(server: server, serverName: "fabric.test")
        let account = try model.registerUser("alice")
        let peer = try InProcessPeer(connection: server, account: account)
        try await peer.uploadKeys(oneTimeKeys: 1)
        let upload = server.exchanges(matching: RequestPattern(.post, "/_matrix/client/v3/keys/upload")).first?.request.body.json
        guard case .parsed(let document) = upload, let keys = try? document.root.member("device_keys").value() else {
            throw WindowGuestSceneError.noDeviceKeys
        }
        let answer: JSONValue = [
            "device_keys": .object(JSONObject(members: [
                JSONObject.Member(key: JSONKey(account.userId.rawValue), value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(account.deviceId.rawValue), value: keys)])))
            ])),
            "failures": [:],
        ]
        return AliceDevice(queryAnswer: answer)
    }
}

/// Why the guest window scene could not go on.
enum WindowGuestSceneError: Error, Equatable {
    /// A security action did not finish.
    case notFinished(String)
    /// The peer's key upload carried no device keys.
    case noDeviceKeys
}
