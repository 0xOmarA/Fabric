import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The reasons a guest meets, worded as ES 1.4.7 words them, against tuwunel (DC 9.10, PN 1.3.7): a refused join by its
/// cause (the window's invite bar and directory, and a notification's `responseNotSent` alert), a token-less read the
/// server refuses, and a room that stops allowing guests, which ends the guest only through the server.
///
/// The guest is signed in through the production sign-in composition and owned by the production `ProcessRuntime`; its
/// commands are the window's own (`MembershipCommand` with the window's or a notification's origin) through the owner's
/// submitter, and the reasons are read by the presentation readers the window builds on (`RoomStandingModel`,
/// `JoinRefusals`, `RoomDepartures`, `DirectoryReaderPreviews`) and worded by FabricUI's `GuestCopy`.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestWordingIntegrationTests {
    /// A public room without `m.room.guest_access` refuses the guest's join with 403 and reads "This room doesn't allow
    /// guests."; a member invites the guest to such a room (its stripped state names no guest access), the window's
    /// Accept meets the same 403 and the invite bar shows the sentence with the invite still there, and Decline then
    /// leaves (the member reads `leave`) although the refused join stood first in the room's lane; a notification's
    /// Accept of a second such invite presents `responseNotSent` with the sentence. A 403 the proxy gives to a room whose
    /// preview said `can_join` and whose join rule is public reads "<server> can't reach this room from a guest account.",
    /// as does a join the proxy answers 404 and one it answers 502 with tuwunel's "No server available to assist in
    /// joining." (the server had no one to ask), which ends at once instead of being retried. An alias join resolves the alias and joins by room ID: no `/join/{alias}`.
    @Test func guestJoinFailuresAreWordedByCause() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let presenter = try #require(scenario.environment.presenter as? RecordingPresenter)
            try presenter.center.setAuthorization(.authorized)
            let run = try await GuestRun.start(scenario)
            let steps = GuestWordingSteps(scenario: scenario, run: run, member: member)
            let closed = try await steps.createRoom(guests: .absent, joinRule: "public")
            let invited = try await steps.createRoom(guests: .absent, joinRule: "invite")
            let notified = try await steps.createRoom(guests: .absent, joinRule: "invite")
            let unreachable = try await steps.createRoom(guests: .canJoin, joinRule: "public", history: "world_readable")
            let missing = try await steps.createRoom(guests: .canJoin, joinRule: "public")
            let noOneToAsk = try await steps.createRoom(guests: .canJoin, joinRule: "public")
            let aliased = try await steps.createRoom(guests: .canJoin, joinRule: "public", alias: "guests-\(UUID().uuidString.prefix(6).lowercased())")
            _ = try await scenario.proxy.addRule(steps.joinMatch(unreachable), .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN"])), forward: .never))
            _ = try await scenario.proxy.addRule(steps.joinMatch(missing), .replace(ReplacementResponse(status: 404, body: .json(["errcode": "M_NOT_FOUND"])), forward: .never))
            _ = try await scenario.proxy.addRule(
                steps.joinMatch(noOneToAsk),
                .replace(
                    ReplacementResponse(status: 502, body: .json(["errcode": "M_UNKNOWN", "error": "No server available to assist in joining."])),
                    forward: .never))
            try await steps.invite(to: invited)
            try await steps.invite(to: notified)
            try await GuestRooms.waitForRooms([invited, notified], of: run)
            let inviteNotification = try await steps.presentedIdentifier(of: .invite, in: presenter)
            let mark = try await scenario.proxy.logMark()

            // Act
            let closedRefusal = try await steps.refusalOfJoin(closed, origin: .ui, known: .otherOrUnknown)
            let invitedBar = try await steps.acceptThroughTheBar(invited)
            try await steps.submit(MembershipCommand(room: invited, action: .leave), origin: .ui)
            let declined = try await steps.memberSees(run.row.userId, in: invited, as: "leave")
            let failedAfterDecline = try await steps.failedJoin(in: invited)
            _ = try await steps.refusalOfJoin(notified, origin: .notificationResponse(inviteNotification), known: .otherOrUnknown)
            let alert = try await steps.presentedBody(of: .responseNotSent, in: presenter)
            let preview = try await DirectoryReader(device: steps.device, sender: scenario.coordinator).previewSummary(of: .room(unreachable), via: [])
            let unreachableRefusal = try await steps.refusalOfJoin(unreachable, origin: .ui, known: preview.guestsCanJoin ? .canJoin : .otherOrUnknown)
            let missingRefusal = try await steps.refusalOfJoin(missing, origin: .ui, known: .otherOrUnknown)
            let noOneToAskRefusal = try await steps.refusalOfJoin(noOneToAsk, origin: .ui, known: .otherOrUnknown)
            let resolved = try await DirectoryReader(device: steps.device, sender: scenario.coordinator).resolve(try RoomAlias("#\(aliased.alias):fabric.test"))
            try await steps.submit(MembershipCommand(room: resolved.room, action: .join(via: [])), origin: .ui)
            try await GuestRooms.waitForRooms([aliased.room], of: run)
            let log = try await scenario.proxy.log(since: mark).filter { $0.accessToken == run.tokenText }
            let row = try await run.current()
            await run.stop()

            // Assert
            #expect(closedRefusal.guest == .roomDoesNotAllowGuests)
            #expect(GuestCopy.joinRefusal(closedRefusal) == "This room doesn't allow guests.")
            #expect(invitedBar == .invited(.acceptRefused(try #require(invitedBar.refusal))))
            #expect(invitedBar.refusal.map(GuestCopy.joinRefusal) == "This room doesn't allow guests.")
            #expect(declined)
            #expect(failedAfterDecline == .none)
            #expect(alert == "This room doesn't allow guests.")
            #expect(preview.guestsCanJoin)
            #expect(unreachableRefusal.guest == .unreachableFromGuest(try ServerName("fabric.test")))
            #expect(GuestCopy.joinRefusal(unreachableRefusal) == "fabric.test can't reach this room from a guest account.")
            #expect(missingRefusal.guest == .unreachableFromGuest(try ServerName("fabric.test")))
            #expect(noOneToAskRefusal.guest == .unreachableFromGuest(try ServerName("fabric.test")))
            #expect(GuestCopy.joinRefusal(noOneToAskRefusal) == "fabric.test can't reach this room from a guest account.")
            #expect(log.filter { ($0.path.removingPercentEncoding ?? $0.path).hasSuffix("/rooms/\(noOneToAsk.rawValue)/join") }.count == 1)
            #expect(resolved.room == aliased.room)
            #expect(!log.contains { ($0.path.removingPercentEncoding ?? $0.path).contains("/join/") })
            #expect(log.contains { ($0.path.removingPercentEncoding ?? $0.path).hasSuffix("/rooms/\(aliased.room.rawValue)/join") })
            #expect(row.stage == .active)
        }
    }

    /// A default tuwunel refuses the guest's token-less `GET /publicRooms` with 401 `M_MISSING_TOKEN` itself (strong
    /// oracle): the read is the directory hidden from guests, worded "fabric.test doesn't show its room directory to
    /// guests.". On `tokenlessReads: .profilesNeedAToken` tuwunel refuses the token-less profile read, and the profile
    /// card shows the name the member event holds. The proxy refuses the token-less `room_summary` of a world-readable
    /// room, and the preview is built from the room's listed state read. In every case the account stays `active` and no
    /// refresh or logout is asked for.
    @Test func guestTokenlessReadsRefusedByTheServerAreWorded() async throws {
        // Arrange
        let defaults = InstanceVariant(suite: "guests", guests: .allowed)
        let profiles = InstanceVariant(suite: "guests", guests: .allowed, tokenlessReads: .profilesNeedAToken)

        // Act
        let directory = try await GuestTokenlessReads.directory(on: defaults)
        let profile = try await GuestTokenlessReads.profileAndSummary(on: profiles)

        // Assert
        #expect(directory.refusal == .rejected(.missingToken, status: 401))
        #expect(directory.hidden)
        #expect(directory.sentence == "fabric.test doesn't show its room directory to guests.")
        #expect(directory.tokenless)
        #expect(directory.stage == .active)
        #expect(directory.sessionRequests == 0)
        #expect(profile.lookupFailed)
        #expect(profile.storedName == .named(UserText("Hosty")))
        #expect(profile.preview?.name == UserText("World readable"))
        #expect(profile.preview?.worldReadable == true)
        #expect(profile.stateRead)
        #expect(profile.stage == .active)
        #expect(profile.sessionRequests == 0)
    }

    /// `guests: .allowedWithOperator`: a member turns a room's guest access to `forbidden`; tuwunel leaves the guest joined
    /// and so does Fabric, which sends no leave (strong oracle). The operator's `users force-leave-room` writes the leave
    /// in the guest's name, and the room reads as left with "This room no longer allows guests."; in a second room that
    /// stopped allowing guests the member removes the guest with a reason, and the room shows the member's removal line
    /// with the member's name and the reason; a room that still allows guests and removes the guest shows a removal line
    /// too. No leave or member write of the guest's own reaches the server.
    @Test func aRoomThatStopsAllowingGuestsEndsTheGuestOnlyThroughTheServer() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let run = try await GuestRun.start(scenario)
            let steps = GuestWordingSteps(scenario: scenario, run: run, member: member)
            try await steps.setDisplayName("Hosty")
            let stopped = try await steps.createRoom(guests: .canJoin, joinRule: "public")
            let removedThere = try await steps.createRoom(guests: .canJoin, joinRule: "public")
            let removedHere = try await steps.createRoom(guests: .canJoin, joinRule: "public")
            for room in [stopped, removedThere, removedHere] {
                try await GuestRooms.join(room, run: run)
            }
            try await GuestRooms.waitForRooms([stopped, removedThere, removedHere], of: run)
            let mark = try await scenario.proxy.logMark()

            // Act
            try await steps.setGuestAccess("forbidden", in: stopped)
            try await steps.setGuestAccess("forbidden", in: removedThere)
            try await steps.waitForGuestAccessForbidden(in: [stopped, removedThere])
            let stillJoined = try await steps.ownMembership(in: stopped)
            let serverStillJoined = try await steps.memberSees(run.row.userId, in: stopped, as: "join")
            try await scenario.instance.operatorCommand("users force-leave-room \(run.row.userId.rawValue) \(stopped.rawValue)")
            let stoppedLine = try await steps.departure(in: stopped)
            try await steps.kick(in: removedThere, reason: "spam")
            let removedThereLine = try await steps.departure(in: removedThere)
            try await steps.kick(in: removedHere, reason: "quiet please")
            let removedHereLine = try await steps.departure(in: removedHere)
            let standing = try await steps.standing(of: stopped)
            let log = try await scenario.proxy.log(since: mark).filter { $0.accessToken == run.tokenText }
            await run.stop()

            // Assert
            #expect(stillJoined == .known(.joined))
            #expect(serverStillJoined)
            #expect(stoppedLine.departure == .roomStoppedAllowingGuests)
            #expect(GuestCopy.departureLine(stoppedLine) == "This room no longer allows guests.")
            #expect(GuestCopy.departureOffersAccount(stoppedLine))
            #expect(removedThereLine.departure == .removed(by: member.userID, reason: UserText("spam")))
            #expect(GuestCopy.departureLine(removedThereLine) == "Hosty removed you: spam")
            #expect(GuestCopy.departureLine(removedHereLine) == "Hosty removed you: quiet please")
            #expect(standing == .left(stoppedLine))
            #expect(log.filter(GuestWordingSteps.isOwnMembershipWrite).isEmpty, "\(log.filter(GuestWordingSteps.isOwnMembershipWrite).map(\.path))")
        }
    }
}

/// The token-less reads of the second test, each on its own server.
enum GuestTokenlessReads {
    /// What the directory read showed.
    struct Directory: Sendable {
        /// The read's failure.
        let refusal: NetworkFailure?
        /// Whether it is the directory hidden from guests.
        let hidden: Bool
        /// Its sentence.
        let sentence: String
        /// Whether every directory request went without a token.
        let tokenless: Bool
        /// The guest's stage after it.
        let stage: AccountStage
        /// The refresh and logout requests made.
        let sessionRequests: Int
    }

    /// What the profile and summary reads showed.
    struct ProfileAndSummary: Sendable {
        /// Whether the profile lookup failed.
        let lookupFailed: Bool
        /// The name the stored member events give.
        let storedName: StoredMemberName
        /// The preview the summary read built.
        let preview: RoomPreviewSummary?
        /// Whether the room's state was read with the guest's token.
        let stateRead: Bool
        /// The guest's stage after it.
        let stage: AccountStage
        /// The refresh and logout requests made.
        let sessionRequests: Int
    }

    /// The guest reads the directory list of a default tuwunel.
    static func directory(on variant: InstanceVariant) async throws -> Directory {
        try await GuestScenario.with(variant) { scenario in
            let run = try await GuestRun.start(scenario)
            let device = OwnDevice(user: run.row.userId, device: run.row.deviceId, account: run.account)
            let mark = try await scenario.proxy.logMark()
            var refusal: NetworkFailure?
            let reader = DirectoryReader(device: device, sender: scenario.coordinator)
            let query = PublicRoomsQuery(search: nil, server: nil, limit: 30, since: nil)
            do throws(NetworkFailure) {
                _ = try await reader.publicRooms(query)
            } catch {
                refusal = error
            }
            let log = try await scenario.proxy.log(since: mark)
            let row = try await run.current()
            await run.stop()
            let directoryRequests = log.filter { $0.path.hasSuffix("/publicRooms") }
            return Directory(
                refusal: refusal, hidden: refusal.map(GuestTokenlessRefusal.refusesTokenlessRead) ?? false,
                sentence: GuestCopy.directoryHidden(run.row.userId.server),
                tokenless: !directoryRequests.isEmpty && directoryRequests.allSatisfy { $0.accessToken == nil }, stage: row.stage,
                sessionRequests: log.filter(GuestWordingSteps.isSessionRequest).count)
        }
    }

    /// The guest reads a member's profile on a server that needs a token for it, and previews a world-readable room whose
    /// token-less summary the proxy refuses.
    static func profileAndSummary(on variant: InstanceVariant) async throws -> ProfileAndSummary {
        try await GuestScenario.with(variant) { scenario in
            let member = try await scenario.instance.registerUser(prefix: "host")
            let run = try await GuestRun.start(scenario)
            let steps = GuestWordingSteps(scenario: scenario, run: run, member: member)
            try await steps.setDisplayName("Hosty")
            let shared = try await steps.createRoom(guests: .canJoin, joinRule: "public")
            try await GuestRooms.join(shared, run: run)
            try await steps.waitForMemberName(of: member.userID, in: shared)
            let readable = try await steps.createRoom(guests: .canJoin, joinRule: "public", name: "World readable", history: "world_readable")
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .get, path: "/room_summary/"),
                .replace(ReplacementResponse(status: 401, body: .json(["errcode": "M_MISSING_TOKEN", "error": "Missing token"])), forward: .never))
            let mark = try await scenario.proxy.logMark()
            let lookup = await ServerPeopleDirectory(account: run.account, user: run.row.userId, sender: scenario.coordinator).profile(of: member.userID)
            let readers = try scenario.readers(of: run.account)
            let stored = try await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.displayName(of: member.userID, in: snapshot) }.value
            let preview = try? await DirectoryReaderPreviews(reader: DirectoryReader(device: steps.device, sender: scenario.coordinator))
                .summary(of: .room(readable), via: [])
            let log = try await scenario.proxy.log(since: mark)
            let row = try await run.current()
            await run.stop()
            let failed: Bool =
                switch lookup {
                case .failed: true
                case .found, .notFound, .cancelled: false
                }
            return ProfileAndSummary(
                lookupFailed: failed, storedName: stored, preview: preview,
                stateRead: log.contains {
                    ($0.path.removingPercentEncoding ?? $0.path).hasSuffix("/rooms/\(readable.rawValue)/state") && $0.accessToken == run.tokenText && $0.status == 200
                },
                stage: row.stage, sessionRequests: log.filter(GuestWordingSteps.isSessionRequest).count)
        }
    }
}

/// What a room's creator sets for guests.
enum CreatedGuestAccess {
    /// No `m.room.guest_access` event: guests are forbidden.
    case absent
    /// `can_join`.
    case canJoin
}

/// A created room with the alias local part it was created with.
struct AliasedRoom: Sendable {
    /// The room.
    let room: RoomId
    /// The alias local part.
    let alias: String
}

/// The steps of the guest wording scenarios: the member's raw requests to tuwunel, the guest's production commands and
/// the presentation readers the window builds on.
struct GuestWordingSteps: Sendable {
    /// The scenario.
    let scenario: GuestScenario
    /// The guest.
    let run: GuestRun
    /// The member who sets the rooms up.
    let member: TestAccount

    /// The guest's device.
    var device: OwnDevice {
        OwnDevice(user: run.row.userId, device: run.row.deviceId, account: run.account)
    }

    /// A room the member creates with `guests` and `joinRule`, named `name`, with history visibility `history`. The
    /// preset is `public_chat`, the one that writes no `m.room.guest_access` of its own (`private_chat` writes
    /// `can_join`), and the initial state sets the join rule.
    func createRoom(guests: CreatedGuestAccess, joinRule: String, name: String = "Room", history: String = "shared") async throws -> RoomId {
        try await createRoom(guests: guests, joinRule: joinRule, name: name, history: history, alias: nil).room
    }

    /// A room the member creates with `guests`, `joinRule` and the alias local part `alias`.
    func createRoom(guests: CreatedGuestAccess, joinRule: String, alias: String) async throws -> AliasedRoom {
        try await createRoom(guests: guests, joinRule: joinRule, name: "Aliased", history: "shared", alias: alias)
    }

    /// The room creation.
    private func createRoom(guests: CreatedGuestAccess, joinRule: String, name: String, history: String, alias: String?) async throws -> AliasedRoom {
        var initial: [JSONValue] = [
            ["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": .string(joinRule)]],
            ["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": .string(history)]],
        ]
        if case .canJoin = guests {
            initial.append(["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]])
        }
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "preset", value: "public_chat"), JSONObject.Member(key: "name", value: .string(name)),
            JSONObject.Member(key: "initial_state", value: .array(initial)),
        ]
        if let alias {
            members.append(JSONObject.Member(key: "room_alias_name", value: .string(alias)))
        }
        let text = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: .object(JSONObject(members: members))), as: member
        ).requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return AliasedRoom(room: try RoomId(text), alias: alias ?? "")
    }

    /// The member invites the guest to `room`.
    func invite(to room: RoomId) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/invite", body: ["user_id": .string(run.row.userId.rawValue)]),
            as: member
        ).requiring(status: 200..<300, path: "invite")
    }

    /// The member sets their display name.
    func setDisplayName(_ name: String) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/profile/\(GuestRooms.encoded(member.userID.rawValue))/displayname", body: ["displayname": .string(name)]),
            as: member
        ).requiring(status: 200..<300, path: "displayname")
    }

    /// The member sets `room`'s guest access.
    func setGuestAccess(_ access: String, in room: RoomId) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/state/m.room.guest_access/", body: ["guest_access": .string(access)]),
            as: member
        ).requiring(status: 200..<300, path: "guest_access")
    }

    /// The member removes the guest from `room` with `reason`.
    func kick(in room: RoomId, reason: String) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/kick",
                body: ["user_id": .string(run.row.userId.rawValue), "reason": .string(reason)]),
            as: member
        ).requiring(status: 200..<300, path: "kick")
    }

    /// The proxy match of the guest's join of `room` (`POST /rooms/{roomId}/join`, encoded or not).
    func joinMatch(_ room: RoomId) -> ProxyMatch {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        return ProxyMatch(method: .post, path: "/rooms/[^/]*\(NSRegularExpression.escapedPattern(for: local))[^/]*/join$")
    }

    /// Submits `payload` on its room's lane through the guest owner's production submitter with `origin`; returns the
    /// intent the command becomes.
    @discardableResult
    func submit(_ payload: MembershipCommand, origin: CommandOrigin) async throws -> IntentID {
        let owner = try await scenario.owner(of: run.account, in: run.runtime)
        return IntentID(try await owner.submitter.submit(try Command(payload, lane: .serial(.room(payload.room)), origin: origin)).id)
    }

    /// Joins `room` with `origin` and returns the refusal the store holds once the join failed, worded for a guest
    /// with `known` as what a preview said of guests; a join that does not fail in time is reported with where its
    /// intent stands and what the proxy saw of it.
    func refusalOfJoin(_ room: RoomId, origin: CommandOrigin, known: KnownGuestAccess) async throws -> JoinRefusal {
        let mark = try await scenario.proxy.logMark()
        let intent = try await submit(MembershipCommand(room: room, action: .join(via: [])), origin: origin)
        let readers = try scenario.readers(of: run.account)
        let own = run.row.userId
        do {
            return try await eventuallyFinds("the join of \(room.rawValue) failed", timeout: .seconds(60)) {
                try await readers.read { snapshot throws(StoreFailure) -> JoinRefusal? in
                    guard case .failed(let failed) = try FailedJoins.newest(in: room, in: snapshot) else {
                        return nil
                    }
                    return try JoinRefusals.refusal(of: failed, in: room, own: own, access: .guest, known: known, snapshot: snapshot)
                }.value
            }
        } catch {
            let header = try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }.value
            let seen = try await scenario.proxy.log(since: mark).map { "\($0.method) \($0.path) \($0.status.map(String.init) ?? "-")" }
            throw GuestWordingFailure.joinDidNotFail("\(header)", seen)
        }
    }

    /// The window's Accept of the invite to `room` (a join by room ID on its lane), read back through the invite bar's
    /// model once the join failed.
    func acceptThroughTheBar(_ room: RoomId) async throws -> RoomStanding {
        try await submit(MembershipCommand(room: room, action: .join(via: [])), origin: .ui)
        let owner = try await scenario.owner(of: run.account, in: run.runtime)
        return try await Self.standing(of: room, own: run.row.userId, readers: owner.readers, feed: owner.feed) { standing in
            if case .invited(.acceptRefused) = standing { true } else { false }
        }
    }

    /// The invite bar's standing of `room` once it is left.
    func standing(of room: RoomId) async throws -> RoomStanding {
        let owner = try await scenario.owner(of: run.account, in: run.runtime)
        return try await Self.standing(of: room, own: run.row.userId, readers: owner.readers, feed: owner.feed) { standing in
            if case .left = standing { true } else { false }
        }
    }

    /// The standing a `RoomStandingModel` over `readers` and `feed` shows once `done` holds, driven by paced frames.
    @MainActor
    private static func standing(
        of room: RoomId, own: UserId, readers: ReaderPool, feed: ChangeFeed, until done: @Sendable (RoomStanding) -> Bool
    ) async throws -> RoomStanding {
        let frames = PacedFrames()
        let model = RoomStandingModel(
            room: room, own: own, capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))), reader: readers,
            feed: feed, scheduler: frames)
        try await frames.drive("the standing of \(room.rawValue) settles", timeout: .seconds(60)) { done(model.standing) }
        return model.standing
    }

    /// The departure line of `room` once the guest's store shows it left.
    func departure(in room: RoomId) async throws -> DepartureLine {
        let readers = try scenario.readers(of: run.account)
        let own = run.row.userId
        return try await eventuallyFinds("the guest left \(room.rawValue)", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) -> DepartureLine? in
                guard case .left(let line) = try RoomDepartures.read(room, own: own, access: .guest, in: snapshot) else {
                    return nil
                }
                return line
            }.value
        }
    }

    /// The newest failed join waiting in `room`'s lane.
    func failedJoin(in room: RoomId) async throws -> FailedJoinLookup {
        let readers = try scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in try FailedJoins.newest(in: room, in: snapshot) }.value
    }

    /// The guest's own membership of `room` as its store holds it.
    func ownMembership(in room: RoomId) async throws -> Knowledge<OwnMembershipFact> {
        let readers = try scenario.readers(of: run.account)
        let own = run.row.userId
        return try await readers.read { snapshot throws(StoreFailure) in try RoomFacts(account: own).ownMembership(of: room, in: snapshot) }.value
    }

    /// Waits until the guest's store holds `rooms`' guest access as `forbidden`.
    func waitForGuestAccessForbidden(in rooms: [RoomId]) async throws {
        let readers = try scenario.readers(of: run.account)
        _ = try await eventuallyFinds("the guest's store sees guests forbidden", timeout: .seconds(60)) {
            let all = try await readers.read { snapshot throws(StoreFailure) -> Bool in
                for room in rooms {
                    guard case .known(.forbidden) = try RoomGuestAccess.read(of: room, in: snapshot) else {
                        return false
                    }
                }
                return true
            }.value
            return all ? true : nil
        }
    }

    /// Waits until the guest's store holds a display name for `user` in `room`.
    func waitForMemberName(of user: UserId, in room: RoomId) async throws {
        let readers = try scenario.readers(of: run.account)
        _ = try await eventuallyFinds("the guest's store names the member", timeout: .seconds(60)) {
            let name = try await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.displayName(of: user, in: snapshot) }.value
            if case .named = name { return true }
            return nil
        }
    }

    /// Whether the member reads `user`'s membership of `room` as `membership`, within a minute.
    func memberSees(_ user: UserId, in room: RoomId, as membership: String) async throws -> Bool {
        let scenario = scenario
        let member = member
        return try await eventuallyFinds("the member sees \(membership)", timeout: .seconds(60)) {
            try await GuestRooms.membership(of: user, in: room, as: member, scenario: scenario) == membership ? true : nil
        }
    }

    /// The identifier of the first notification of `category` the presenter shows.
    func presentedIdentifier(of category: NotificationCategory, in presenter: RecordingPresenter) async throws -> NotificationIdentifier {
        try await eventuallyFinds("a \(category) notification is shown", timeout: .seconds(60)) {
            try Self.adds(in: presenter).first { $0.category == category }?.identifier
        }
    }

    /// The body of the first notification of `category` the presenter shows.
    func presentedBody(of category: NotificationCategory, in presenter: RecordingPresenter) async throws -> String {
        try await eventuallyFinds("a \(category) notification is shown", timeout: .seconds(60)) {
            try Self.adds(in: presenter).first { $0.category == category }?.content.body
        }
    }

    /// Every request the center's journal shows added.
    private static func adds(in presenter: RecordingPresenter) throws -> [PresenterRequest] {
        try presenter.center.journal().compactMap { entry in
            guard case .add(let request, _, _) = entry else {
                return nil
            }
            return request
        }
    }

    /// Whether a logged request changes the guest's own membership (a leave, a member state write).
    static func isOwnMembershipWrite(_ entry: ProxyLogEntry) -> Bool {
        let path = entry.path.removingPercentEncoding ?? entry.path
        return path.hasSuffix("/leave") || path.contains("/state/m.room.member/")
    }

    /// Whether a logged request refreshes or ends the session.
    static func isSessionRequest(_ entry: ProxyLogEntry) -> Bool {
        entry.path.hasSuffix("/refresh") || entry.path.hasSuffix("/logout") || entry.path.hasSuffix("/logout/all")
    }
}

extension RoomStanding {
    /// The refusal of an invite whose Accept the server refused.
    var refusal: JoinRefusal? {
        guard case .invited(.acceptRefused(let refusal)) = self else {
            return nil
        }
        return refusal
    }
}

/// Why a wording scenario could not go on.
enum GuestWordingFailure: Error {
    /// The join never failed: where its intent stood and the proxy's log of the wait.
    case joinDidNotFail(String, [String])
}
