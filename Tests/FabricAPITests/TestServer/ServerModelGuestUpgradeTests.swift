import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Testing

/// `ServerModel`'s emulated guest upgrades other than in place: each `GuestUpgrade` case answers `POST /register`
/// carrying `guest_access_token` as its documentation says. I-GUEST and the guest-upgrade crash matrix rely on these
/// emulations, so a wrong one would let those tests pass wrongly.
struct ServerModelGuestUpgradeTests {
    /// An upgrade onto another device keeping the old token: after the registration-token challenge the answer names
    /// the guest's user on a new device under a new token; the old token still answers for the old device, and both
    /// now act as a full user.
    @Test func anotherDeviceUpgradeKeepingTheOldTokenAnswersANewDeviceOfTheNowFullUser() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.anotherDevice(.kept))
        let guestAccount = try world.model.registerGuest()
        let guestToken = try #require(ModelClient(server: world.server, account: guestAccount).tokenText())

        // Act
        let upgrade = await StagedUpgrade.run(on: world, body: ["password": "pw", "guest_access_token": .string(guestToken)])
        let newToken = upgrade.answer.json?.field("access_token")?.textValue ?? ""
        let oldWhoami = await StagedUpgrade.whoami(on: world, token: guestToken)
        let newWhoami = await StagedUpgrade.whoami(on: world, token: newToken)

        // Assert
        #expect(upgrade.challenge.status == 401)
        #expect(upgrade.challenge.json?.field("flows") == [["stages": ["m.login.registration_token"]]])
        #expect(upgrade.answer.status == 200)
        #expect(upgrade.answer.json?.field("user_id")?.textValue == guestAccount.userId.rawValue)
        #expect(upgrade.answer.json?.field("device_id")?.textValue != guestAccount.deviceId.rawValue)
        #expect(newToken != guestToken)
        #expect(oldWhoami.status == 200)
        #expect(oldWhoami.json?.field("device_id")?.textValue == guestAccount.deviceId.rawValue)
        #expect(oldWhoami.json?.field("is_guest") == nil)
        #expect(newWhoami.status == 200)
        #expect(newWhoami.json?.field("device_id") == upgrade.answer.json?.field("device_id"))
        #expect(newWhoami.json?.field("is_guest") == nil)
    }

    /// An upgrade onto another device revoking the old token at the answer: the answer names the guest's user on a new
    /// device under a new token, the old token is answered 401 `M_UNKNOWN_TOKEN`, and the new one acts as a full user.
    @Test func anotherDeviceUpgradeRevokingTheOldTokenAnswersANewDeviceAndRejectsTheOldToken() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.anotherDevice(.revokedAtAnswer))
        let guestAccount = try world.model.registerGuest()
        let guestToken = try #require(ModelClient(server: world.server, account: guestAccount).tokenText())

        // Act
        let upgrade = await StagedUpgrade.run(on: world, body: ["password": "pw", "guest_access_token": .string(guestToken)])
        let newToken = upgrade.answer.json?.field("access_token")?.textValue ?? ""
        let oldWhoami = await StagedUpgrade.whoami(on: world, token: guestToken)
        let newWhoami = await StagedUpgrade.whoami(on: world, token: newToken)

        // Assert
        #expect(upgrade.challenge.status == 401)
        #expect(upgrade.answer.status == 200)
        #expect(upgrade.answer.json?.field("user_id")?.textValue == guestAccount.userId.rawValue)
        #expect(upgrade.answer.json?.field("device_id")?.textValue != guestAccount.deviceId.rawValue)
        #expect(newToken != guestToken)
        #expect(oldWhoami.status == 401)
        #expect(oldWhoami.json?.field("errcode")?.textValue == "M_UNKNOWN_TOKEN")
        #expect(newWhoami.status == 200)
        #expect(newWhoami.json?.field("user_id")?.textValue == guestAccount.userId.rawValue)
        #expect(newWhoami.json?.field("device_id") == upgrade.answer.json?.field("device_id"))
        #expect(newWhoami.json?.field("is_guest") == nil)
    }

    /// An upgrade that registers another user: after the registration-token challenge the answer names a separate
    /// full user `<username>-other-<n>`, while the guest keeps its token and stays a guest.
    @Test func anotherUserUpgradeRegistersASeparateFullUserAndLeavesTheGuestAGuest() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.anotherUser)
        let guestAccount = try world.model.registerGuest()
        let guestToken = try #require(ModelClient(server: world.server, account: guestAccount).tokenText())
        let body: JSONValue = ["username": "visitor", "password": "pw", "guest_access_token": .string(guestToken)]

        // Act
        let upgrade = await StagedUpgrade.run(on: world, body: body)
        let newToken = upgrade.answer.json?.field("access_token")?.textValue ?? ""
        let guestWhoami = await StagedUpgrade.whoami(on: world, token: guestToken)
        let otherWhoami = await StagedUpgrade.whoami(on: world, token: newToken)

        // Assert
        let user = upgrade.answer.json?.field("user_id")?.textValue ?? ""
        #expect(upgrade.challenge.status == 401)
        #expect(upgrade.answer.status == 200)
        #expect(user.hasPrefix("@visitor-other-"))
        #expect(user.hasSuffix(":example.org"))
        #expect(newToken != guestToken)
        #expect(guestWhoami.json?.field("user_id")?.textValue == guestAccount.userId.rawValue)
        #expect(guestWhoami.json?.field("is_guest") == true)
        #expect(otherWhoami.json?.field("user_id")?.textValue == user)
        #expect(otherWhoami.json?.field("is_guest") == nil)
        #expect(world.model.current(guestAccount)?.kind == .guest)
    }

    /// An upgrade that leaves the guest a guest: after the registration-token challenge the answer names the guest's
    /// own user, device and token, and the user is still a guest.
    @Test func stillGuestUpgradeAnswersTheGuestsOwnDeviceAndTokenAndChangesNothing() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.stillGuest)
        let guestAccount = try world.model.registerGuest()
        let guestToken = try #require(ModelClient(server: world.server, account: guestAccount).tokenText())

        // Act
        let upgrade = await StagedUpgrade.run(on: world, body: ["password": "pw", "guest_access_token": .string(guestToken)])
        let whoami = await StagedUpgrade.whoami(on: world, token: guestToken)

        // Assert
        #expect(upgrade.challenge.status == 401)
        #expect(upgrade.answer.status == 200)
        #expect(upgrade.answer.json?.field("user_id")?.textValue == guestAccount.userId.rawValue)
        #expect(upgrade.answer.json?.field("device_id")?.textValue == guestAccount.deviceId.rawValue)
        #expect(upgrade.answer.json?.field("access_token")?.textValue == guestToken)
        #expect(whoami.status == 200)
        #expect(whoami.json?.field("is_guest") == true)
        #expect(world.model.current(guestAccount) == guestAccount)
    }

    /// An upgrade refused with `M_USER_IN_USE` is answered 400 with that code before any stage (no flows, no session),
    /// and the guest stays a guest.
    @Test func upgradeRefusedWithUserInUseIsAnswered400BeforeAnyStage() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.refused(errcode: "M_USER_IN_USE"))
        let guestAccount = try world.model.registerGuest()
        let guestToken = try #require(ModelClient(server: world.server, account: guestAccount).tokenText())
        let anonymous = ModelClient(server: world.server, account: nil)

        // Act
        let refused = await anonymous.call(.post, "register", body: ["password": "pw", "guest_access_token": .string(guestToken)])
        let whoami = await StagedUpgrade.whoami(on: world, token: guestToken)

        // Assert
        #expect(refused.status == 400)
        #expect(refused.json?.field("errcode")?.textValue == "M_USER_IN_USE")
        #expect(refused.json?.field("flows") == nil)
        #expect(refused.json?.field("session") == nil)
        #expect(whoami.json?.field("is_guest") == true)
    }

    /// An upgrade refused with any other code (`M_FORBIDDEN` here) is answered 403 with that code before any stage,
    /// and the guest stays a guest.
    @Test func upgradeRefusedWithAnotherErrcodeIsAnswered403BeforeAnyStage() async throws {
        // Arrange
        let world = try await ModelWorld.make(time: ManualTimeSource())
        world.model.setGuestUpgrade(.refused(errcode: "M_FORBIDDEN"))
        let guestAccount = try world.model.registerGuest()
        let guestToken = try #require(ModelClient(server: world.server, account: guestAccount).tokenText())
        let anonymous = ModelClient(server: world.server, account: nil)

        // Act
        let refused = await anonymous.call(.post, "register", body: ["password": "pw", "guest_access_token": .string(guestToken)])
        let whoami = await StagedUpgrade.whoami(on: world, token: guestToken)

        // Assert
        #expect(refused.status == 403)
        #expect(refused.json?.field("errcode")?.textValue == "M_FORBIDDEN")
        #expect(refused.json?.field("flows") == nil)
        #expect(refused.json?.field("session") == nil)
        #expect(whoami.json?.field("is_guest") == true)
    }
}

/// The two requests of an upgrade through the model's registration-token stage, made anonymously: the first draws the
/// challenge, the second completes the stage with the challenge's session.
struct StagedUpgrade {
    /// The answer to the request without `auth`.
    let challenge: ModelAnswer
    /// The answer to the request completing the stage.
    let answer: ModelAnswer

    /// Sends `body` to `POST /register` on `world`'s server, then again with the registration-token stage completed.
    static func run(on world: ModelWorld, body: JSONValue) async -> StagedUpgrade {
        let anonymous = ModelClient(server: world.server, account: nil)
        let challenge = await anonymous.call(.post, "register", body: body)
        let session = challenge.json?.field("session")?.textValue ?? ""
        let answer = await anonymous.call(
            .post, "register",
            body: body.setting(
                "auth", to: ["type": "m.login.registration_token", "token": "model-registration-token", "session": .string(session)]))
        return StagedUpgrade(challenge: challenge, answer: answer)
    }

    /// `GET /account/whoami` under the bearer token `token`, which may be one no `ModelAccount` holds (an answer's).
    static func whoami(on world: ModelWorld, token: String) async -> ModelAnswer {
        let request = ServerRequest(.get, "/_matrix/client/v3/account/whoami", caller: .bearer(AccessToken(token)))
        guard case .answered(let answer) = await world.server.exchange(request) else {
            return ModelAnswer(status: 0, json: nil)
        }
        return ModelAnswer(status: answer.status, json: try? JSONDocument.parse(answer.body).root.value())
    }
}
