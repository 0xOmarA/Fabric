import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricMedia
import FabricRuntime
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The own profile through Settings' backend (`ProfileSettings`, as `AccountSettings.profile` composes it) against
/// tuwunel (R094, R163, owner decision 7): the display name reaches the user's rooms, an empty one is deleted on a v1.16
/// server, the photo is uploaded and named in `avatar_url`, a field the server manages sends nothing, "Share my time
/// zone" writes, follows and removes `m.tz`, and another user's shared time zone is read for their details.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct OwnProfileIntegrationTests {
    /// Alice renames herself in Settings; Bob, with whom she shares a room, reads the new name in her member event.
    @Test func displayNameSetFromSettingsReachesAnotherMember() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")
            let room = try await run.sharedRoom(creator: run.user, member: bob)
            let profile = run.profile(zone: { TimeZone.gmt })

            // Act
            let outcome = await profile.setDisplayName("Settings Alice")
            let member = try await run.memberContent(of: run.user, in: room, readBy: bob)

            // Assert
            #expect(outcome == .done)
            #expect(Self.text("displayname", in: member) == "Settings Alice")
            #expect(profile.profile == .loaded(OwnProfile(displayName: "Settings Alice", avatar: nil, timeZone: .notShared)))
        }
    }

    /// An empty name on a v1.16 server deletes the field: `DELETE /profile/{user}/displayname` goes out and the profile
    /// has no display name afterwards.
    @Test func clearingDisplayNameDeletesTheFieldOnV116Servers() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let profile = run.profile(zone: { TimeZone.gmt })
            _ = await profile.setDisplayName("Short Lived")

            // Act
            let outcome = await profile.setDisplayName("")
            let deletes = try await run.profileRequests("DELETE", field: "displayname")
            let stored = try await run.profileText("displayname", of: run.user)

            // Assert
            #expect(outcome == .done)
            #expect(deletes.map(\.status) == [200])
            #expect(stored == nil)
        }
    }

    /// `m.profile_fields` disallowing `displayname`: the rename is refused with the capability and no `PUT` is sent.
    @Test func displayNameManagedByServerSendsNothing() async throws {
        try await AccountPolicyRun.with(capabilities: ["m.profile_fields": ["enabled": true, "disallowed": ["displayname"]]]) { @MainActor run in
            // Arrange
            let profile = run.profile(zone: { TimeZone.gmt })

            // Act
            let outcome = await profile.setDisplayName("Not Allowed")
            let puts = try await run.profileRequests("PUT", field: "displayname")

            // Assert
            #expect(outcome == .notPermittedByServer(.capability(.profileFields)))
            #expect(profile.editability.displayName == .managedByServer(.capability(.profileFields)))
            #expect(puts.isEmpty)
        }
    }

    /// A picked picture is rendered, uploaded and set: `avatar_url` names an `mxc` whose download is exactly the rendered
    /// JPEG, and Alice's member event in a room she shares with Bob carries it.
    @Test func profilePhotoUploadsThenSetsAvatarUrl() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")
            let room = try await run.sharedRoom(creator: run.user, member: bob)
            let picture = try Self.picture()
            let expected = try ProfilePhotoRenderer.render(.file(picture), limit: nil)
            let profile = run.profile(zone: { TimeZone.gmt })

            // Act
            let outcome = await profile.setPhoto(picture)
            let avatar = try #require(try await run.profileText("avatar_url", of: run.user))
            let downloaded = try await run.download(avatar, as: bob)
            let member = try await run.memberContent(of: run.user, in: room, readBy: bob)

            // Assert
            #expect(outcome == .done)
            #expect([UInt8](downloaded) == expected.bytes)
            #expect(Self.text("avatar_url", in: member) == avatar)
        }
    }

    /// Removing the photo deletes `avatar_url`: `DELETE /profile/{user}/avatar_url` goes out and the profile has none.
    @Test func removingPhotoDeletesAvatarUrl() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let profile = run.profile(zone: { TimeZone.gmt })
            _ = await profile.setPhoto(try Self.picture())

            // Act
            let outcome = await profile.removePhoto()
            let deletes = try await run.profileRequests("DELETE", field: "avatar_url")
            let stored = try await run.profileText("avatar_url", of: run.user)

            // Assert
            #expect(outcome == .done)
            #expect(deletes.map(\.status) == [200])
            #expect(stored == nil)
        }
    }

    /// `m.profile_fields` disallowing `avatar_url`: the photo is refused with nothing uploaded and no `PUT`.
    @Test func photoEditOfAServerManagedAvatarSendsNothing() async throws {
        try await AccountPolicyRun.with(capabilities: ["m.profile_fields": ["enabled": true, "disallowed": ["avatar_url"]]]) { @MainActor run in
            // Arrange
            let profile = run.profile(zone: { TimeZone.gmt })

            // Act
            let outcome = await profile.setPhoto(try Self.picture())
            let media = try await run.requests { $0.path.hasPrefix("/_matrix/media/") }
            let puts = try await run.profileRequests("PUT", field: "avatar_url")

            // Assert
            #expect(outcome == .notPermittedByServer(.capability(.profileFields)))
            #expect(media.isEmpty)
            #expect(puts.isEmpty)
        }
    }

    /// "Share my time zone" on a Mac in Berlin writes `m.tz`; when the Mac moves to Tokyo the profile follows; turning it
    /// off removes the field.
    @Test func sharingTheTimeZoneWritesFollowsAndRemovesMTz() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let mac = try MacTimeZone("Europe/Berlin")
            let profile = run.profile(zone: { mac.current })
            await profile.refresh()
            let before = profile.timeZoneSharing

            // Act
            let shared = await profile.shareTimeZone(.share)
            let berlin = try await run.profileText("m.tz", of: run.user)
            try mac.move(to: "Asia/Tokyo")
            let followed = await profile.systemTimeZoneChanged()
            let tokyo = try await run.profileText("m.tz", of: run.user)
            let stopped = await profile.shareTimeZone(.stopSharing)
            let after = try await run.profileText("m.tz", of: run.user)

            // Assert
            #expect(before == .off)
            #expect([shared, followed, stopped] == [.done, .done, .done])
            #expect(berlin == "Europe/Berlin")
            #expect(tokyo == "Asia/Tokyo")
            #expect(after == nil)
            #expect(profile.timeZoneSharing == .off)
        }
    }

    /// Bob shares `Asia/Tokyo`; Alice's profile read of Bob finds that zone, and Carol, who shares none, finds none.
    @Test func anotherUsersSharedTimeZoneIsReadForTheirDetails() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")
            let carol = try await run.scenario.instance.registerUser(prefix: "carol")
            let path = "/_matrix/client/v3/profile/\(AccountPolicyRun.encoded(bob.userID.rawValue))/m.tz"
            _ = try await run.scenario.instance.request(RawAdminRequest(method: .put, path: path, body: ["m.tz": "Asia/Tokyo"]), as: bob)
                .requiring(status: 200..<300, path: path)

            // Act
            let bobs = await run.people.sharedTimeZone(of: bob.userID)
            let carols = await run.people.sharedTimeZone(of: carol.userID)

            // Assert
            #expect(bobs == .found(.shared(try #require(TimeZone(identifier: "Asia/Tokyo")))))
            #expect(carols == .found(.notShared))
        }
    }

    /// The text member `key` of a JSON object.
    static func text(_ key: String, in value: JSONValue) -> String? {
        guard case .object(let object) = value, case .string(let text)? = object[JSONKey(key)] else {
            return nil
        }
        return text
    }

    /// A 600 × 400 BMP of deterministic noise in the test's scratch folder, as a user picks it.
    static func picture() throws -> URL {
        let width = 600
        let height = 400
        let rowBytes = (width * 3 + 3) / 4 * 4
        var file: [UInt8] = Array("BM".utf8)
        for value in [UInt32(54 + rowBytes * height), 0, 54, 40, UInt32(width), UInt32(height)] {
            file += little(value)
        }
        file += [1, 0, 24, 0]
        for value in [UInt32(0), UInt32(rowBytes * height), 2_835, 2_835, 0, 0] {
            file += little(value)
        }
        var state: UInt32 = 0x1234_5678
        for _ in 0..<height {
            var row = [UInt8](repeating: 0, count: rowBytes)
            for index in 0..<(width * 3) {
                state = state &* 1_664_525 &+ 1_013_904_223
                row[index] = UInt8(truncatingIfNeeded: state >> 24)
            }
            file += row
        }
        let url = try TestScratch.newFolder(named: "picked").appending(path: "picked.bmp")
        try Data(file).write(to: url)
        return url
    }

    /// `value` as four little-endian bytes.
    static func little(_ value: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
    }
}
