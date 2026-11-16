import FabricAppRole
import FabricCore
import FabricJSON
import FabricStrings
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The identity server through the app as it ships (requirement 6; DESIGN 3.24.4; client-server-api "Identity server
/// account data"; identity-service-api.md): Settings › Accounts › Server Settings shows the account's identity server
/// from its account data and its homeserver's suggestion, checks a server before using it, writes the choice to
/// `m.identity_server` and follows a choice made in another client.
///
/// Oracles: tuwunel's account data for the choice (the strong one), and `IdentityServerStandIn` for what reached the
/// identity server (the weaker one: written beside the code from the same specification, so it can share a
/// misreading). The stand-in asks tuwunel whose OpenID token a registration carries, so a registration it accepted was
/// made with a token tuwunel issued to the account. tuwunel's `m.3pid_changes` is rewritten to enabled on the app's
/// listener where a test needs the row (`launchAppWithIdentityServer`), and left as tuwunel sends it where a test shows
/// the row withheld.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityServerCapabilityTests {
    /// Alice's Server Settings show Ask when needed with the suggested server, and nothing is sent to the identity
    /// server for showing it. Other… refuses a plain http address without sending anything, then checks the stand-in
    /// (status, registration with an OpenID token tuwunel issued, `/hash_details`) and only then writes it to
    /// `m.identity_server` on tuwunel. None writes `"base_url": null`, and a server chosen in another client shows.
    @Test func serverSettingsChooseCheckAndTurnOffTheIdentityServerInAccountData() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true)
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer != nil }
            let shown = form.facts.identityServer
            let sentForShowing = identity.requests

            // Act
            await app.perform(.identityServer(.choose(.other)), on: form)
            let sheet = form.identityServerSheet
            await app.perform(.identityServer(.use("http://id.capability.test")), on: form)
            try await app.settle("the https refusal") { form.identityServerSheet != .checking }
            let refused = form.identityServerSheet
            let sentForRefusal = identity.requests
            await app.perform(.identityServer(.use(identity.base.absoluteString)), on: form)
            try await app.settle("the checked server in use") { form.facts.identityServer?.current == .server("id.capability.test") }
            let sheetAfterUse = form.identityServerSheet
            let written = try await scenario.accountData("m.identity_server", of: alice)
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("None") { form.facts.identityServer?.current == IdentityServerShown.none }
            let turnedOff = try await scenario.accountData("m.identity_server", of: alice)
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            try await app.settle("the server another client chose") { form.facts.identityServer?.current == .server("id.capability.test") }

            // Assert
            #expect(shown?.current == .askWhenNeeded)
            #expect(shown?.suggestion?.server == "id.capability.test")
            #expect(shown?.suggestion?.by == alice.userID.server.hostname)
            #expect(shown?.failure == nil)
            #expect(sentForShowing.isEmpty)
            #expect(sheet == .entering(problem: nil))
            #expect(refused == .entering(problem: "Identity servers must use https."))
            #expect(sentForRefusal.isEmpty)
            #expect(sheetAfterUse == nil)
            #expect(Array(identity.requests.prefix(3)) == ["GET /_matrix/identity/v2", "POST /_matrix/identity/v2/account/register", "GET /_matrix/identity/v2/hash_details"])
            #expect(written == ["base_url": .string("https://id.capability.test")])
            #expect(turnedOff == ["base_url": .null])
        }
    }

    /// Alice chooses the suggested server and, while its check waits on the identity server's `/hash_details`, chooses
    /// None. None is written, and the earlier check, answered afterwards, writes nothing: `m.identity_server` stays
    /// `"base_url": null` and the row stays None. Before, the check that passed last wrote its server over None, so the
    /// account used an identity server the person had just declined.
    @Test(.timeLimit(.minutes(3)))
    func aCheckOfAnEarlierChoiceWritesNothingAfterNoneWasChosen() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true)
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer != nil }
            identity.holdNext("/hash_details")

            // Act
            await app.perform(.identityServer(.choose(.suggested)), on: form)
            try await app.settle("the suggested server's check held at /hash_details") { identity.heldCount == 1 }
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("None") { form.facts.identityServer?.current == IdentityServerShown.none }
            let afterNone = try await scenario.accountData("m.identity_server", of: alice)
            identity.releaseHeld()
            try await app.settle("the earlier check's answer") { identity.heldCount == 0 }
            let afterTheCheck = try await scenario.accountData("m.identity_server", of: alice)
            let shown = form.facts.identityServer?.current

            // Assert
            #expect(afterNone == ["base_url": .null])
            #expect(afterTheCheck == ["base_url": .null])
            #expect(shown == IdentityServerShown.none)
        }
    }

    /// On tuwunel's own answer, which disables `m.3pid_changes` (its email sender is not configured), the account can
    /// neither be found by address nor have addresses bound, so Server Settings draw no identity server section, and
    /// nothing reaches any identity server.
    @Test func serverSettingsLeaveTheIdentityServerOutWhereTheServerForbidsAddressChanges() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true, threePidChanges: false)
            _ = try await app.signIn(alice)

            // Act
            let form = try await app.openServerSettings()
            let row = try app.session.settings.identityServer
            try await app.settle("the server's facts read") { row.offer != .unknown }

            // Assert
            #expect(row.offer == .notOffered)
            #expect(form.facts.identityServer == nil)
            #expect(identity.requests.isEmpty)
        }
    }

    /// The privacy policy the terms tests' stand-in asks the user to accept.
    static let privacy = StandInPolicy(id: "privacy_policy", version: "1.0", name: "Privacy Policy", url: "https://id.capability.test/terms/privacy-1.0.html")

    /// A server with terms (identity-service-api.md "Terms of service"): Other…'s check meets `M_TERMS_NOT_SIGNED` and
    /// shows "Terms of id.capability.test" with the policy. Not Now accepts nothing, posts nothing to `/terms` and
    /// writes no `m.identity_server`; Agree posts the policy's URL to the identity server, appends it to
    /// `m.accepted_terms` on tuwunel, and only then is the server used.
    @Test func termsSheetGatesTheIdentityServerUntilTheUserAgrees() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, policies: [Self.privacy])
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer != nil }

            // Act
            await app.perform(.identityServer(.choose(.other)), on: form)
            await app.perform(.identityServer(.use(identity.base.absoluteString)), on: form)
            try await app.settle("the terms sheet") { form.termsSheet != nil }
            let asked = form.termsSheet
            await app.perform(.identityServer(.declineTerms), on: form)
            try await app.settle("the declined check") { form.identityServerSheet != .checking }
            let declined = form.identityServerSheet
            let choiceAfterDeclining = try await scenario.accountData("m.identity_server", of: alice)
            let termsAfterDeclining = try await scenario.accountData("m.accepted_terms", of: alice)
            let postedAfterDeclining = identity.requests.filter { $0 == "POST /_matrix/identity/v2/terms" }
            await app.perform(.identityServer(.use(identity.base.absoluteString)), on: form)
            try await app.settle("the terms sheet again") { form.termsSheet != nil }
            await app.perform(.identityServer(.agreeTerms), on: form)
            try await app.settle("the server in use") { form.facts.identityServer?.current == .server("id.capability.test") }
            let accepted = try await scenario.accountData("m.accepted_terms", of: alice)
            let chosen = try await scenario.accountData("m.identity_server", of: alice)

            // Assert
            #expect(asked?.server == "id.capability.test")
            #expect(asked?.policies.map(\.name) == ["Privacy Policy"])
            #expect(asked?.policies.map(\.url) == [URL(string: Self.privacy.url)])
            #expect(declined == .entering(problem: L10n.identityServerTermsNotAccepted(server: "id.capability.test")))
            #expect(choiceAfterDeclining == nil)
            #expect(termsAfterDeclining == nil)
            #expect(postedAfterDeclining.isEmpty)
            #expect(accepted == ["accepted": [.string(Self.privacy.url)]])
            #expect(identity.accepted[alice.userID.rawValue] == [Self.privacy.url])
            #expect(chosen == ["base_url": .string("https://id.capability.test")])
            #expect(form.termsSheet == nil)
            #expect(form.facts.identityServer?.termsMissing == false)
        }
    }

    /// A server chosen in another client whose terms the user never accepted: Server Settings say so and offer Accept
    /// Terms… (reading the server's terms needs no token, so nothing registers for showing it); Agree records the policy
    /// at the identity server and in `m.accepted_terms` on tuwunel, and the line goes.
    @Test func acceptTermsInServerSettingsRecordsTheMissingPolicy() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, policies: [Self.privacy])
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the missing terms") { form.facts.identityServer?.termsMissing == true }
            let sentForShowing = identity.requests

            // Act
            await app.perform(.identityServer(.acceptTerms), on: form)
            try await app.settle("the terms sheet") { form.termsSheet != nil }
            await app.perform(.identityServer(.agreeTerms), on: form)
            try await app.settle("the terms accepted") { form.facts.identityServer?.termsMissing == false }
            let accepted = try await scenario.accountData("m.accepted_terms", of: alice)

            // Assert
            #expect(sentForShowing == ["GET /_matrix/identity/v2/terms"])
            #expect(accepted == ["accepted": [.string(Self.privacy.url)]])
            #expect(identity.accepted[alice.userID.rawValue] == [Self.privacy.url])
        }
    }

    /// Add People by email (DESIGN 3.17.4; `third_party_invites.md`): with an identity server chosen whose terms are
    /// accepted, Alice adds "carol@…" (bound to Carol at the identity server) and "newcomer@…" (bound to nobody). The
    /// hashed lookup finds Carol, who is invited as a Matrix user (tuwunel's member event); the newcomer's invitation is
    /// stored at the identity server and its `m.room.third_party_invite` reaches the room on tuwunel, sent by Alice. The
    /// Members tab lists it as a pending invitation, and Revoke empties the event on tuwunel and the row goes.
    ///
    /// tuwunel refuses invitations by address (`M_THREEPID_DENIED`, "not implemented"), so the stand-in plays the
    /// homeserver's half of that one request: what `/store-invite` stores, and the event, sent to tuwunel with Alice's
    /// own token. Everything else is tuwunel's.
    @Test func addPeopleInvitesByEmailAndTheMembersTabRevokesThePendingInvitation() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice)
            identity.bind(StandInAddress(medium: "email", address: "carol@example.org"), to: carol.userID.rawValue)
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let sheet = try await app.inviteByAddress(["carol@example.org", "newcomer@example.org"])
            let results = if case .finished(let results) = sheet.model.state { results } else { [InviteResult]() }
            let invited = try await scenario.server.membership(of: carol.userID, in: room, as: alice)
            let stateAfterInviting = try await scenario.server.state(of: room, as: alice)
            let stored = identity.invitations
            let token = try #require(stored.first?.token)
            let pending = try await app.membersTab { rows in rows.contains { if case .pendingInvite = $0 { true } else { false } } }
            try await app.handleDetails(.revokeInvite(token))
            let after = try await app.membersTab { rows in !rows.contains { if case .pendingInvite = $0 { true } else { false } } }
            let stateAfterRevoking = try await scenario.server.state(of: room, as: alice)

            // Assert
            #expect(results.map(\.invitee) == [.email("carol@example.org"), .email("newcomer@example.org")])
            #expect(results.map(\.outcome) == [.invited, .invitedByEmail])
            #expect(invited?.string("membership") == "invite")
            #expect(stored.map(\.address) == [StandInAddress(medium: "email", address: "newcomer@example.org")])
            #expect(stored.map(\.room) == [room.rawValue])
            #expect(stored.map(\.sender) == [alice.userID.rawValue])
            let event = stateAfterInviting.latest("m.room.third_party_invite", stateKey: token)
            #expect(event?.sender == alice.userID)
            #expect(event?.string("display_name") == "ne...@...")
            let shownInvite = pending.lazy.compactMap { row in if case .pendingInvite(let invite) = row { invite } else { nil } }.first
            #expect(shownInvite?.id == token)
            #expect(shownInvite?.name == "ne...@...")
            #expect(shownInvite?.revocable == true)
            #expect(!after.contains { if case .pendingInvite = $0 { true } else { false } })
            #expect(stateAfterRevoking.latest("m.room.third_party_invite", stateKey: token)?.content == .object(JSONObject()))
            #expect(identity.requests.contains("POST /_matrix/identity/v2/lookup"))
        }
    }

    /// New Group or Room inviting by email (DESIGN 3.17.4): the People step takes "carol@…" (bound to Carol) and
    /// "newcomer@…" (bound to nobody); the room is created on tuwunel with Carol invited as a Matrix user, and the
    /// newcomer's `m.room.third_party_invite` in the new room, sent by Alice. tuwunel creates the room itself; it ignores
    /// `invite_3pid`, so the stand-in plays that member's half (`IdentityServerStandIn`).
    @Test func newRoomInvitesByEmailAtCreation() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice)
            identity.bind(StandInAddress(medium: "email", address: "carol@example.org"), to: carol.userID.rawValue)
            _ = try await app.signIn(alice)

            // Act
            let room = try await app.createRoomInvitingByAddress(named: "Launch", ["carol@example.org", "newcomer@example.org"])
            let state = try await scenario.server.state(of: room, as: alice)

            // Assert
            #expect(state.member(carol.userID)?.string("membership") == "invite")
            #expect(identity.invitations.map(\.address) == [StandInAddress(medium: "email", address: "newcomer@example.org")])
            #expect(identity.invitations.map(\.room) == [room.rawValue])
            let token = identity.invitations.first?.token ?? ""
            #expect(state.latest("m.room.third_party_invite", stateKey: token)?.sender == alice.userID)
            #expect(state.latest("m.room.name")?.string("name") == "Launch")
        }
    }

    /// "Let people find me" (DESIGN 3.24.2; identity-service-api.md "Establishing associations"): Alice's address,
    /// which tuwunel lists on her account, shows a box that is not known yet, and showing it registers nothing and looks
    /// nothing up at the identity server (Fabric holds no token for it): its anonymous terms read is all it receives. Checking it opens a validation session at the identity server,
    /// the confirmation sheet takes the code, and the bind goes through the homeserver: the identity server then finds
    /// Alice by the address and the box is checked. Unchecking unbinds it, and the address stays on her account.
    ///
    /// tuwunel has no `/account/3pid/bind` or `/unbind`, so the stand-in plays the homeserver's half of those two
    /// requests; the address list is tuwunel's.
    @Test func letPeopleFindMeBindsAndUnbindsAnAddressAtTheIdentityServer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await scenario.giveEmail("alice@example.org", to: alice)
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice)
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("the find-me box") { form.facts.findMe?.boxes["alice@example.org"] != nil }
            let shown = form.facts.findMe
            let sentForShowing = identity.requests

            // Act
            await app.perform(.findMe("alice@example.org", true), on: form)
            try await app.settle("the confirmation sheet") { form.findMeSheet != nil }
            let sheet = form.findMeSheet
            await app.perform(.submitFindMeCode(IdentityServerStandIn.code), on: form)
            try await app.settle("the box checked") { form.facts.findMe?.boxes["alice@example.org"] == .checked }
            let bound = identity.bindings
            await app.perform(.findMe("alice@example.org", false), on: form)
            try await app.settle("the box unchecked") { form.facts.findMe?.boxes["alice@example.org"] == .unchecked }
            let listed = try await scenario.listedAddresses(of: alice)

            // Assert
            #expect(shown?.server == "id.capability.test")
            #expect(shown?.boxes == ["alice@example.org": .unknown])
            #expect(shown?.busy == false)
            #expect(sentForShowing.allSatisfy { $0 == "GET /_matrix/identity/v2/terms" })
            #expect(sheet == .confirming(address: "alice@example.org", server: "id.capability.test", problem: nil))
            #expect(bound == [StandInAddress(medium: "email", address: "alice@example.org"): alice.userID.rawValue])
            #expect(identity.bindings.isEmpty)
            #expect(listed == ["alice@example.org"])
            #expect(form.findMeSheet == nil)
        }
    }

    /// Alice's address is bound and its box checked. Account Information is opened again, and its lookup waits at the
    /// identity server; meanwhile she unchecks the box, the address is unbound and the read-back's lookup finds nobody.
    /// The older lookup, answered last, does not check the box again: it stays unchecked, as the identity server holds
    /// it. Before, the box ticked itself again though the address was unbound.
    @Test(.timeLimit(.minutes(3)))
    func anOlderFindMeLookupThatLandsLastDoesNotCheckTheBoxAgain() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await scenario.giveEmail("alice@example.org", to: alice)
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice)
            _ = try await app.signIn(alice)
            let first = try await app.openAccountInformation()
            try await app.settle("the find-me box") { first.facts.findMe?.boxes["alice@example.org"] != nil }
            await app.perform(.findMe("alice@example.org", true), on: first)
            try await app.settle("the confirmation sheet") { first.findMeSheet != nil }
            await app.perform(.submitFindMeCode(IdentityServerStandIn.code), on: first)
            try await app.settle("the box checked") { first.facts.findMe?.boxes["alice@example.org"] == .checked }
            identity.holdNext("/lookup")

            // Act
            let form = try await app.openAccountInformation()
            try await app.settle("the reopened pane's lookup held") { identity.heldCount == 1 }
            await app.perform(.findMe("alice@example.org", false), on: form)
            try await app.settle("the box unchecked") { form.facts.findMe?.boxes["alice@example.org"] == .unchecked }
            identity.releaseHeld()
            try await app.settle("the older lookup's answer") { identity.heldCount == 0 }
            let shown = form.facts.findMe?.boxes["alice@example.org"]

            // Assert
            #expect(identity.bindings.isEmpty)
            #expect(shown == .unchecked)
        }
    }

    /// Defect B23-1: on tuwunel's own answer, which disables `m.3pid_changes`, Account Information draws no Add Email or
    /// Phone Number pull-down (it could only fail) and says in its place that the server does not allow it; the same
    /// account behind an answer that allows it gets the pull-down.
    @Test func emailAndPhoneLeaveOutAddWhereTheServerForbidsContactChanges() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, _) = try await scenario.launchAppWithIdentityServer(for: alice, threePidChanges: false)
            _ = try await app.signIn(alice)

            // Act
            let form = try await app.openAccountInformation()
            try await app.settle("the server's facts read") { form.facts.contactChanges != .unknown && form.facts.contacts != .loading }

            // Assert
            #expect(form.facts.contactChanges == .managed)
            #expect(form.facts.removesContacts == false)
            #expect(form.facts.findMe == nil)
        }
    }

    /// The other side of B23-1: where the server allows contact changes, the pull-down is drawn.
    @Test func emailAndPhoneOfferAddWhereTheServerAllowsContactChanges() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, _) = try await scenario.launchAppWithIdentityServer(for: alice)
            _ = try await app.signIn(alice)

            // Act
            let form = try await app.openAccountInformation()
            try await app.settle("the server's facts read") { form.facts.contactChanges != .unknown && form.facts.contacts != .loading }

            // Assert
            #expect(form.facts.contactChanges == .offered)
            #expect(form.facts.addsContacts)
        }
    }

    /// Where tuwunel's own answer disables `m.3pid_changes`, an identity server named in the account data (by another
    /// client) does not make Add People or New Room take email addresses: tuwunel refuses invitations by address, and
    /// no identity server control is offered there to set one up. Nothing reaches the identity server. Whether the form
    /// takes addresses is read into a Bool first, so a failing expectation describes it at once: describing the inviter
    /// itself walks the account.
    @Test func emailInvitationsAreLeftOutWhereTheServerForbidsContactChanges() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true, threePidChanges: false)
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window

            // Act
            await app.act { window.openConversationDetails() }
            try await app.settle("the details sheet") { window.details.sheet != nil }
            let details = try #require(window.details.sheet)
            await app.act { details.handle(.invitePeople) }
            try await app.settle("Add People") { window.shownForm(InviteSheetController.self) != nil }
            let invite = try #require(window.shownForm(InviteSheetController.self))
            let row = try app.session.settings.identityServer
            try await app.settle("the identity server read") { row.offer != .unknown }
            let takesEmail = invite.model.addresses != nil

            // Assert
            #expect(takesEmail == false)
            #expect(row.emailInvitations == false)
            #expect(identity.requests.isEmpty)
        }
    }

    /// A pending invitation by email that Bob made in a room whose invite level Alice does not reach: her Members tab
    /// lists it without Revoke, since tuwunel would refuse her `m.room.third_party_invite`. Bob created the room, so he
    /// outranks every level without being listed in `users` (room version 12's creators).
    @Test func membersTabLeavesOutRevokeBelowTheInviteLevel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let levels: JSONValue = ["invite": 50, "users_default": 0, "events_default": 0, "state_default": 50, "ban": 50, "kick": 50, "redact": 50]
            try await bob.setState("m.room.power_levels", content: levels, in: room)
            try await bob.setState(
                "m.room.third_party_invite", stateKey: "bobsinvite",
                content: ["display_name": "ne...@...", "key_validity_url": "https://id.capability.test/_matrix/identity/v2/pubkey/isvalid", "public_key": "c3RhbmQ"],
                in: room)
            let (app, _) = try await scenario.launchAppWithIdentityServer(for: alice)
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let rows = try await app.membersTab { rows in rows.contains { if case .pendingInvite = $0 { true } else { false } } }

            // Assert
            let shownInvite = rows.lazy.compactMap { row in if case .pendingInvite(let invite) = row { invite } else { nil } }.first
            #expect(shownInvite?.id == "bobsinvite")
            #expect(shownInvite?.revocable == false)
            #expect(!rows.contains(.addPeople))
        }
    }
}
