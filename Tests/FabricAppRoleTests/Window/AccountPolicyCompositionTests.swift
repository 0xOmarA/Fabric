import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The account-management policy through the composed window (owner decision 15, EI 1.34 "Account management policy"):
/// the shown account's settings read the policy of the account's own server, over the stored facts the owner's operations
/// read, with a fact the store lacks read from the server once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountPolicyCompositionTests {
    /// The settings' account-management policy reads the shown account's server: on an OAuth server the password opens
    /// its page, which does not list `org.matrix.profile`, while deactivation, which it does not list either, and signing
    /// out everywhere are withheld (CR-W14-25); a legacy server's answer would have made them native.
    @Test func settingsPolicyOfAnOAuthAccountLinksItsPageAndWithholdsWhatItDoesNotList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 200, body: SettingsCompositionTests.managedMetadata)
        let permissions = open.session.settings.serverPermissions

        // Act
        let policy = await open.scene.settled { await permissions.policy(trace: TraceID.random()) }
        await open.close()

        // Assert
        #expect(policy.signOutEverywhere == .unavailable(.accountManagementPage))
        #expect(policy.deactivation == .unavailable(.accountManagementPage))
        #expect(policy.passwordChange == .accountManagement(try #require(URL(string: "https://offline.invalid/manage"))))
    }

    /// The window's capabilities follow the stored account policy from the first read (R092 step 3): with
    /// `m.profile_fields` disallowing `displayname` and `m.change_password` disabled in the stored facts, the member is
    /// offered neither the name nor the password, while the photo stays offered.
    @Test func windowCapabilitiesFollowTheStoredAccountPolicy() async throws {
        // Arrange
        let capabilities = ServerCapabilities(
            changePassword: BooleanCapability(enabled: false), profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"]))
        let facts = ServerFacts(
            versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(capabilities), mediaConfig: .unknown(.notYetLoaded),
            authMetadata: .confirmedAbsent, refreshedAt: try CommitSeq(1))

        // Act
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        let current = open.session.capabilities.current
        await open.close()

        // Assert
        #expect(current.availability(of: .setDisplayName) == .notOfferedByServer(.capability(.profileFields)))
        #expect(current.availability(of: .changePassword) == .notOfferedByServer(.capability(.changePassword)))
        #expect(current.availability(of: .setProfilePhoto) == .offered)
    }

    /// Settings' profile renames the user through the account's owner (`PUT /profile/{user}/displayname`) and reads
    /// the profile back from the server afterwards.
    @Test func settingsProfileRenamesThroughTheOwnerAndReadsTheProfileBack() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.put, Self.profilePath + "/displayname", status: 200, body: "{}")
        transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Renamed"}"#)
        let profile = open.session.settings.profile

        // Act
        let outcome = await profile.setDisplayName("Renamed")
        let shown = profile.profile
        let puts = transport.count(.put, Self.profilePath + "/displayname")
        await open.close()

        // Assert
        #expect(outcome == .done)
        #expect(puts == 1)
        #expect(shown == .loaded(OwnProfile(displayName: "Renamed", avatar: nil, timeZone: .notShared)))
    }

    /// Settings' moderation offers nothing on a server whose capabilities grant no account moderation, and a lock asked
    /// anyway sends no `PUT /admin/lock/{userId}`.
    @Test func settingsModerationWithoutTheCapabilityOffersAndSendsNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.put, Self.carolLockPath, status: 200, body: #"{"locked":true}"#)
        let moderation = open.session.settings.moderation

        // Act
        let offer = await moderation.availability(for: Self.carol)
        let outcome = await moderation.setLocked(.on, for: Self.carol)
        let puts = transport.count(.put, Self.carolLockPath)
        await open.close()

        // Assert
        #expect(offer == .notOffered(.notGranted))
        #expect(outcome == .notPermittedByServer)
        #expect(puts == 0)
    }

    /// Settings' moderation on a server whose `m.account_moderation` grants locking: lock is offered for Carol, a user
    /// of the account's server, and the lock goes out through the owner; a user of another server is offered nothing
    /// and a lock of them sends nothing.
    @Test func settingsModerationWithTheCapabilityLocksThroughTheOwner() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: #"{"m.account_moderation":{"lock":true}}"#)
        transport.answer(.put, Self.carolLockPath, status: 200, body: #"{"locked":true}"#)
        let moderation = open.session.settings.moderation

        let remote = try UserId("@dave:remote.test")

        // Act
        let offer = await moderation.availability(for: Self.carol)
        let outcome = await moderation.setLocked(.on, for: Self.carol)
        let puts = transport.count(.put, Self.carolLockPath)
        let remoteOffer = await moderation.availability(for: remote)
        let remoteOutcome = await moderation.setLocked(.on, for: remote)
        let remotePuts = transport.paths(.put, prefix: "/_matrix/client/v1/admin/lock/@dave")
        await open.close()

        // Assert
        #expect(offer == .offered([.lock]))
        #expect(outcome == .done)
        #expect(puts == 1)
        #expect(remoteOffer == .notOffered(.remoteUser))
        #expect(remoteOutcome == .notPermittedByServer)
        #expect(remotePuts.isEmpty)
    }

    /// A guest's Settings profile offers neither the photo nor "Share my time zone" (`guest_access.md` lists only the
    /// display name), and asking for them anyway sends nothing.
    @Test func guestProfileOffersNoPhotoOrTimeZoneAndSendsNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let profile = open.session.settings.profile
        let picked = try TestScratch.newFolder(named: "picked").appending(path: "picked.png")

        // Act
        let photo = await profile.setPhoto(picked)
        let removal = await profile.removePhoto()
        let timeZone = await profile.shareTimeZone(.share)
        let sharing = profile.timeZoneSharing
        let writes = transport.paths(.put, prefix: Self.profilePath) + transport.paths(.post, prefix: "/_matrix/media/")
        await open.close()

        // Assert
        #expect([photo, removal, timeZone] == [.needsFullAccount, .needsFullAccount, .needsFullAccount])
        #expect(sharing == .needsFullAccount)
        #expect(writes.isEmpty)
    }

    /// A profile that shares Berlin, written by another device, while this Mac is in Tokyo: neither the first showing
    /// nor a refresh writes Tokyo, so the zone the person last changed to or shared elsewhere stays; sharing stays on.
    @Test func neitherShowingNorRefreshingWritesTheMacsZoneOverAnotherDevicesZone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let process = try #require(open.composition.process)
        let surface = open.session.surface
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.get, Self.profilePath, status: 200, body: #"{"m.tz":"Europe/Berlin"}"#)
        transport.answer(.put, Self.profilePath + "/m.tz", status: 200, body: "{}")
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let profile = ProfileSettings.composed(
            owner: surface.owner, readers: surface.readers, feed: surface.feed, sender: process.environment.network.sender, account: surface.key,
            access: .member, user: surface.account.userId, homeserver: surface.account.homeserver,
            staging: process.environment.paths.account(surface.key).stagingFolder, zone: { tokyo }, opener: RecordedPages())

        // Act
        profile.startFollowing()
        await open.scene.settle { profile.profile != .notLoaded }
        await profile.refresh()
        let sharing = profile.timeZoneSharing
        let puts = transport.requests(.put, Self.profilePath + "/m.tz").map { String(decoding: $0.body, as: UTF8.self) }
        await open.close()

        // Assert
        #expect(sharing == .on(try #require(TimeZone(identifier: "Europe/Berlin"))))
        #expect(puts.isEmpty)
    }

    /// Settings' profile follows the account's own member events (R094): a commit that renames the user's member event
    /// (another device renamed the user) makes the composed profile read `GET /profile/{user}` again, once, and show
    /// the server's new name. The account's own name (`AccountSession.ownName`) and Settings' profile share the
    /// account's reads, so the wire carries one read per occasion: one at launch, which Settings shows without asking
    /// again, and one at the rename, after which both show the new name.
    @Test func settingsProfileIsReadAgainWhenACommitRenamesTheOwnMemberEvent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Before"}"#)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: "{}")
        let profile = open.session.settings.profile
        await open.scene.settle { profile.profile != .notLoaded && open.session.ownName != nil }
        let before = (profile.profile, open.session.ownName)
        let readsBefore = transport.count(.get, Self.profilePath)
        transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Renamed elsewhere"}"#)

        // Act
        try await Self.renameOwnMemberEvent(of: open, to: "Renamed elsewhere")
        await open.scene.settle { profile.statistics.renamesFollowed == 1 }
        let readsAfter = transport.count(.get, Self.profilePath)
        let shown = (profile.profile, open.session.ownName)
        await open.close()

        // Assert
        #expect(before.0 == Self.named("Before"))
        #expect(before.1 == UserText("Before"))
        #expect(readsBefore == 1)
        #expect(readsAfter == 2)
        #expect(shown.0 == Self.named("Renamed elsewhere"))
        #expect(shown.1 == UserText("Renamed elsewhere"))
    }

    /// A rename made in Settings sends one read of the profile, the read-back after the write: the member event the
    /// server then syncs for that rename names what the read-back showed, so the account's reads send nothing more,
    /// whether the event commits after the read-back ended or while it is still on the wire (the reads wait for it, then
    /// compare). The account's own name and Settings' profile both show the new name.
    @Test func settingsRenameReadsTheProfileOnceThoughItsMemberEventFollows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answerOnce(.get, Self.profilePath, status: 200, body: #"{"displayname":"Before"}"#)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.put, Self.profilePath + "/displayname", status: 200, body: "{}")
        let profile = open.session.settings.profile
        let reads = open.session.settings.ownProfile
        await open.scene.settle { profile.profile == Self.named("Before") && open.session.ownName != nil }
        let readsBefore = transport.count(.get, Self.profilePath)

        // Act
        transport.answerOnce(.get, Self.profilePath, status: 200, body: #"{"displayname":"First"}"#)
        let first = await open.scene.settled { await profile.setDisplayName("First") }
        try await Self.renameOwnMemberEvent(of: open, to: "First", event: "$own-first")
        await open.scene.settle { reads.renames.read + reads.renames.alreadyRead == 1 }
        let readsAfterFirst = transport.count(.get, Self.profilePath)
        transport.hold(.get, Self.profilePath)
        let renaming = open.scene.begin("test.rename") { await profile.setDisplayName("Second") }
        await transport.waitForRequests(readsAfterFirst + 1, .get, prefix: Self.profilePath)
        try await Self.renameOwnMemberEvent(of: open, to: "Second", event: "$own-second")
        await open.scene.settle { reads.renames.heard == 2 }
        transport.answerOnce(.get, Self.profilePath, status: 200, body: #"{"displayname":"Second"}"#)
        let second = await open.scene.result(of: renaming)
        await open.scene.settle { reads.renames.read + reads.renames.alreadyRead == 2 }
        let readsAfterSecond = transport.count(.get, Self.profilePath)
        let shown = (profile.profile, open.session.ownName)
        await open.close()

        // Assert
        #expect(first == .done)
        #expect(second == .done)
        #expect(readsBefore == 1)
        #expect(readsAfterFirst == 2)
        #expect(readsAfterSecond == 3)
        #expect(reads.renames == OwnProfileRenames(heard: 2, read: 0, alreadyRead: 2))
        #expect(shown.0 == Self.named("Second"))
        #expect(shown.1 == UserText("Second"))
    }

    /// Settings' profile keeps a shared time zone current through the composition (owner decision 7): the Mac moving
    /// from Berlin, the zone the profile shares, to Tokyo reaches the composed profile from the window's time zone
    /// parts, which writes `m.tz` once; the profile's first read, with the Mac still in the shared zone, wrote nothing.
    @Test func macTimeZoneChangeWritesTheSharedTimeZoneThroughTheComposedSettings() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.get, Self.profilePath, status: 200, body: #"{"m.tz":"Europe/Berlin"}"#)
        transport.answer(.put, Self.profilePath + "/m.tz", status: 200, body: "{}")
        let settings = open.session.settings
        let profile = settings.profile
        await open.scene.settle { profile.timeZoneSharing == .on(AppScene.berlin) && settings.followsSystemTimeZone }
        let writesBefore = transport.count(.put, Self.profilePath + "/m.tz")
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))

        // Act
        open.scene.macZone.move(to: tokyo)
        await open.scene.settle { settings.statistics.timeZoneChanges == 1 }
        let puts = transport.requests(.put, Self.profilePath + "/m.tz").map { String(decoding: $0.body, as: UTF8.self) }
        await open.close()

        // Assert
        #expect(writesBefore == 0)
        #expect(puts == [#"{"m.tz":"Asia/Tokyo"}"#])
    }

    /// A person's shared time zone is read for their details on a server that advertises v1.16, the version that defines
    /// `m.tz`.
    @Test func sharedTimeZoneIsReadOnAVersionOneSixteenServer() async throws {
        // Arrange
        let facts = try Self.facts(versions: ["v1.16"])
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"m.tz":"Asia/Tokyo"}"#)

        // Act
        let lookup = await open.session.sharedTimeZone(of: try UserId("@alice:fabric.test"))
        await open.close()

        // Assert
        #expect(lookup == .found(.shared(try #require(TimeZone(identifier: "Asia/Tokyo")))))
    }

    /// Before v1.16 no version defines `m.tz`: the person's time zone is not read and no profile request goes out.
    @Test func sharedTimeZoneIsNotReadBeforeVersionOneSixteen() async throws {
        // Arrange
        let facts = try Self.facts(versions: ["v1.15"])
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        let path = "/_matrix/client/v3/profile/@alice:fabric.test"
        open.scene.transport.answer(.get, path, status: 200, body: #"{"m.tz":"Asia/Tokyo"}"#)

        // Act
        let lookup = await open.session.sharedTimeZone(of: try UserId("@alice:fabric.test"))
        let reads = open.scene.transport.count(.get, path)
        await open.close()

        // Assert
        #expect(lookup == .beforeProfileFields)
        #expect(reads == 0)
    }

    /// The own profile loaded with the display name `name` and nothing else.
    static func named(_ name: String) -> OwnProfileState {
        .loaded(OwnProfile(displayName: name, avatar: nil, timeZone: .notShared))
    }

    /// Renames the user's member event in the window's first room to `name` by the event `event` in one commit of the
    /// owning runtime's writer, as the sync of a rename stores it, so the window's feed carries the membership change. It
    /// waits for the account to be owned first: read before, on a loaded Mac, the account had no runtime yet (UNSTABLE 15:2x).
    static func renameOwnMemberEvent(of open: OpenWindow, to name: String, event: String = "$own-renamed") async throws {
        await open.waitUntilOwned()
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let room = open.rooms[0]
        let member = try AppScene.event(
            #"{"event_id":"\#(event)","type":"m.room.member","state_key":"\#(AppScene.me.rawValue)","sender":"\#(AppScene.me.rawValue)","origin_server_ts":1700000500000,"content":{"membership":"join","displayname":"\#(name)"}}"#,
            in: room)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [member]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: AppScene.me)
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Stored facts of a legacy server advertising `versions`.
    nonisolated static func facts(versions: [String]) throws -> ServerFacts {
        ServerFacts(
            versions: .known(SupportedVersions(versions: versions)), capabilities: .known(ServerCapabilities()), mediaConfig: .unknown(.notYetLoaded),
            authMetadata: .confirmedAbsent, refreshedAt: try CommitSeq(1))
    }

    /// Carol, a user of the account's server.
    static let carol = try! UserId("@carol:fabric.test")

    /// Carol's lock.
    static let carolLockPath = "/_matrix/client/v1/admin/lock/@carol:fabric.test"

    /// The account's own profile path.
    static let profilePath = "/_matrix/client/v3/profile/@me:fabric.test"

    /// Answers the facts the account policy reads as a legacy v1.16 server with `capabilities` (the members of the
    /// `capabilities` object).
    static func answerLegacyFacts(_ transport: CountingTransport, capabilities: String) {
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.16"]}"#)
        transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: #"{"capabilities":\#(capabilities)}"#)
        transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
    }
}

/// The answers of a server's `/auth_metadata` the settings tests script.
extension SettingsCompositionTests {
    /// `GET /auth_metadata`.
    static let authMetadataPath = "/_matrix/client/v1/auth_metadata"

    /// A legacy server's answer: it does not serve the endpoint, so it has no OAuth 2.0 API.
    static let noOAuth = #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#
}
