import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import FabricTestTime
import Testing

/// "Let people find me" and the account's identity server in the homeserver's `id_server` through the composed window
/// (R095, R165; EI 1.37; DESIGN 3.24.2; `administrative_contact.yaml` `bind3PID`, `unbind3pidFromAccount`,
/// `delete3pidFromAccount`, `deactivateAccount`): the shown account's `AccountSettings` from the app's composition, its
/// identity session and operations in the account's owner, the store holding the user's `m.identity_server` choice, and
/// every request, the identity server's included, on the scripted wire. tuwunel refuses binding and unbinding, so this
/// is where they are tested end to end. An address is validated at the chosen identity server (the typed code first, a
/// listed phone number read in the sheet's country) and bound there through the homeserver; it is unbound, removed and
/// the account deactivated naming that server; without a chosen server nothing is offered or sent; and a sheet whose
/// account's owner stopped sends nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ContactFindMeCompositionTests {
    /// A started challenge whose code returns to the test transport.
    private static let contactChallenge = #"{"sid":"mail","submit_url":"https://offline.invalid/_matrix/client/unstable/add_threepid/email/submit_token"}"#

    /// A held resend refuses duplicate writes and a refusal returns to the same code.
    @Test func refusedResendKeepsItsCodeAndDisablesBothCompetingActions() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let tokens = "/_matrix/client/v3/account/3pid/email/requestToken"
        let verify = "/_matrix/client/unstable/add_threepid/email/submit_token"
        let key = open.account.key
        transport.answer(.post, tokens, status: 200, body: Self.contactChallenge)
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        let address = "someone@example.org"
        form.perform(.addContact(.email))
        form.perform(.submitContact(.email(address)))
        await open.scene.settle { form.contactSheet == .enterCode(.email, address: address, problem: nil) }
        transport.hold(.post, tokens)

        // Act
        form.perform(.resendContact)
        let pending = form.contactSheet
        form.perform(.resendContact)
        form.perform(.submitContactCode("123456"))
        await open.scene.settle { transport.count(.post, tokens) == 2 }
        transport.answerOnce(.post, tokens, status: 400, body: #"{"errcode":"M_UNKNOWN","error":"Resend refused"}"#)
        await open.scene.settle { form.contactSheet != pending }
        let reply = form.contactSheet
        let counts = (transport.count(.post, tokens), transport.count(.post, verify))
        await open.close()

        // Assert
        #expect(pending == .resending(.email, address: address, via: .code))
        if case .enterCode(.email, let retained, .some) = reply {
            #expect(retained == address)
        } else {
            Issue.record("Expected the same code step after refusing the resend: \(String(describing: reply))")
        }
        #expect(counts.0 == 2 && counts.1 == 0)
    }

    /// An email: the identity server opens a validation session for the listed address with the token the account
    /// registered there, a wrong code is refused by the identity server and binds nothing, and the right code, sent to
    /// the identity server as typed, is followed by the bind through the homeserver with that session, that server's name
    /// and its token.
    @Test func findMeForAnEmailSubmitsTheTypedCodeThenBindsAtTheChosenIdentityServer() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        transport.answerOnce(.post, "/_matrix/identity/v2/validate/email/submitToken", status: 200, body: #"{"success":false}"#)
        transport.answer(.post, "/_matrix/identity/v2/validate/email/submitToken", status: 200, body: #"{"success":true}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/bind", status: 200, body: "{}")
        let contacts = open.session.settings.contacts
        let terms = CountedTerms()
        await contacts.refresh()
        let offer = contacts.findMe
        let address = try Self.first(contacts.contacts)

        // Act
        let started = await contacts.startFindMe(address, country: "GB", terms: terms)
        guard case .validating(let session) = started else {
            Issue.record("no validation session was opened: \(started)")
            await open.close()
            return
        }
        let wrong = await contacts.finishFindMe(session, code: "000000", terms: terms)
        let bindsAfterTheWrongCode = transport.count(.post, "/_matrix/client/v3/account/3pid/bind")
        let right = await contacts.finishFindMe(session, code: " 12 34 ", terms: terms)
        let opened = try Self.bodies(.post, "/_matrix/identity/v2/validate/email/requestToken", on: transport)
        let submitted = try Self.bodies(.post, "/_matrix/identity/v2/validate/email/submitToken", on: transport)
        let binds = try Self.bodies(.post, "/_matrix/client/v3/account/3pid/bind", on: transport)
        let validationCredentials = transport.requests(.post, "/_matrix/identity/v2/validate/email/requestToken").map(\.authorization)
        await open.close()

        // Assert
        #expect(offer == .offered(try IdentityServerURL(validating: "https://id.example.org")))
        #expect(wrong == .wrongCode)
        #expect(bindsAfterTheWrongCode == 0)
        #expect(right == .done)
        #expect(try opened.map { try $0.decode(String.self, at: "email") } == ["ada@example.org"])
        #expect(validationCredentials == [.identityBearer(IdentityAccessToken("id-token-1"))])
        #expect(try submitted.map { try $0.decode(String.self, at: "token") } == ["000000", " 12 34 "])
        #expect(try submitted.map { try $0.decode(String.self, at: "sid") } == ["is-sid-1", "is-sid-1"])
        #expect(binds.count == 1)
        #expect(try binds.first?.decode(String.self, at: "sid") == "is-sid-1")
        #expect(try binds.first?.decode(String.self, at: "id_server") == "id.example.org")
        #expect(try binds.first?.decode(String.self, at: "id_access_token") == "id-token-1")
        #expect(try binds.first?.decode(String.self, at: "client_secret") == opened.first?.decode(String.self, at: "client_secret"))
        #expect(terms.asked == 0)
    }

    /// A read of email and phone that finds no network keeps the list read before, turns its changes off and says why
    /// under it with Try Again, rather than replacing every address with a failure (C-283).
    @Test func anOfflineReadKeepsTheListReadBefore() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let list = "/_matrix/client/v3/account/3pid"
        transport.answer(.get, list, status: 200, body: #"{"threepids":[{"medium":"email","address":"ava@example.org","validated_at":1,"added_at":1}]}"#)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.contacts == .listed(["ava@example.org"], kinds: ["ava@example.org": .email]) }
        let reads = transport.count(.get, list)
        transport.hold(.get, list)

        // Act
        form.perform(.readContacts)
        await open.scene.settle { transport.count(.get, list) == reads + 1 }
        transport.failHeld()
        await open.scene.settle { form.facts.failures[.contacts] != nil }

        // Assert
        #expect(form.facts.contacts == .listed(["ava@example.org"], kinds: ["ava@example.org": .email]))
        #expect(!form.facts.addsContacts && !form.facts.removesContacts)
        #expect(form.facts.failures[.contacts]?.retry == .readContacts)
        await open.close()
    }

    /// Resend on the add sheet, which the person closes before the server answers, and Add Email Address… opened again:
    /// the late answer changes nothing on the new sheet, which still asks for an address. Before, it replaced the new
    /// sheet with the closed one's "Check Your Email" for the old address.
    @Test func aResendAnsweredAfterItsSheetClosedChangesNothingOnTheNextSheet() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let requestToken = "/_matrix/client/v3/account/3pid/email/requestToken"
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[]}"#)
        transport.answer(.post, requestToken, status: 200, body: #"{"sid":"hs-sid-1"}"#)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.contacts == .listed([]) && form.facts.addsContacts }
        form.perform(.addContact(.email))
        form.perform(.submitContact(.email("ava@example.org")))
        await open.scene.settle { form.contactSheet == .confirming(.email, address: "ava@example.org", problem: nil) }
        transport.hold(.post, requestToken)
        form.perform(.resendContact)
        await open.scene.settle { transport.count(.post, requestToken) == 2 }
        form.perform(.closeContactSheet)
        form.perform(.addContact(.email))
        let reopened = form.contactSheet

        // Act
        transport.answerOnce(.post, requestToken, status: 200, body: #"{"sid":"hs-sid-2"}"#)
        _ = await open.scene.rest()
        let shown = form.contactSheet
        await open.close()

        // Assert
        #expect(reopened == .entering(.email, problem: nil))
        #expect(shown == .entering(.email, problem: nil))
    }

    /// The email and phone card's Add Email Address… through the window's form (3.24.2's
    /// `emailAndPhoneAddByLinkAndCodeThroughTheWindow`): the pull-down is drawn under the empty card and enabled; Continue asks the homeserver to
    /// validate the typed address (`send_attempt` 1), a server that confirms it by its own link shows "Check Your Email",
    /// Resend asks again in the same session with the next attempt, and Continue there adds the address with that
    /// session and closes the sheet.
    @Test func addEmailThroughTheFormValidatesByLinkResendsAndAdds() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let requestToken = "/_matrix/client/v3/account/3pid/email/requestToken"
        let add = "/_matrix/client/v3/account/3pid/add"
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[]}"#)
        transport.answer(.post, requestToken, status: 200, body: #"{"sid":"hs-sid-1"}"#)
        transport.answer(.post, add, status: 200, body: "{}")
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.contacts == .listed([]) && form.facts.addsContacts }

        // Act
        form.perform(.addContact(.email))
        let entering = form.contactSheet
        form.perform(.submitContact(.email("ava@example.org")))
        await open.scene.settle { form.contactSheet == .confirming(.email, address: "ava@example.org", problem: nil) }
        let confirming = form.contactSheet
        form.perform(.resendContact)
        await open.scene.settle { transport.count(.post, requestToken) == 2 }
        form.perform(.finishContact)
        await open.scene.settle { form.contactSheet == nil }
        let asked = try Self.bodies(.post, requestToken, on: transport)
        let added = try Self.bodies(.post, add, on: transport)
        await open.close()

        // Assert
        #expect(entering == .entering(.email, problem: nil))
        #expect(confirming == .confirming(.email, address: "ava@example.org", problem: nil))
        #expect(try asked.map { try $0.decode(String.self, at: "email") } == ["ava@example.org", "ava@example.org"])
        #expect(try asked.map { try $0.decode(Int64.self, at: "send_attempt") } == [1, 2])
        #expect(try asked.last?.decode(String.self, at: "client_secret") == asked.first?.decode(String.self, at: "client_secret"))
        #expect(added.count == 1)
        #expect(try added.first?.decode(String.self, at: "sid") == "hs-sid-1")
    }

    /// A listed phone number (international digits, no `+`) is validated at the identity server as `+` and those digits
    /// in the sheet's country, and with no code typed (the identity server confirms it by its own link) the bind follows
    /// at once, sending the identity server no code.
    @Test func findMeForAPhoneNumberReadsTheListedNumberInTheSheetsCountryAndBindsWithoutACode() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "msisdn", address: "447700900123"))
        transport.answer(.post, "/_matrix/client/v3/account/3pid/bind", status: 200, body: "{}")
        let contacts = open.session.settings.contacts
        let terms = CountedTerms()
        await contacts.refresh()
        let number = try Self.first(contacts.contacts)

        // Act
        let started = await contacts.startFindMe(number, country: "GB", terms: terms)
        guard case .validating(let session) = started else {
            Issue.record("no validation session was opened: \(started)")
            await open.close()
            return
        }
        let finished = await contacts.finishFindMe(session, code: nil, terms: terms)
        let opened = try Self.bodies(.post, "/_matrix/identity/v2/validate/msisdn/requestToken", on: transport)
        let codes = transport.count(.post, "/_matrix/identity/v2/validate/msisdn/submitToken")
        let binds = try Self.bodies(.post, "/_matrix/client/v3/account/3pid/bind", on: transport)
        await open.close()

        // Assert
        #expect(try opened.map { try $0.decode(String.self, at: "phone_number") } == ["+447700900123"])
        #expect(try opened.map { try $0.decode(String.self, at: "country") } == ["GB"])
        #expect(finished == .done)
        #expect(codes == 0)
        #expect(try binds.map { try $0.decode(String.self, at: "sid") } == ["is-sid-1"])
        #expect(try binds.first?.decode(String.self, at: "id_server") == "id.example.org")
    }

    /// Stopping "Let people find me" unbinds the address through the homeserver at the chosen identity server, by name,
    /// and sends the identity server nothing itself.
    @Test func stoppingFindMeUnbindsAtTheChosenIdentityServer() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        transport.answer(.post, "/_matrix/client/v3/account/3pid/unbind", status: 200, body: #"{"id_server_unbind_result":"success"}"#)
        let contacts = open.session.settings.contacts
        await contacts.refresh()
        let address = try Self.first(contacts.contacts)

        // Act
        let stopped = await contacts.stopFindMe(address)
        let unbinds = try Self.bodies(.post, "/_matrix/client/v3/account/3pid/unbind", on: transport)
        let identityRequests = transport.paths(.post, prefix: "/_matrix/identity/")
        await open.close()

        // Assert
        #expect(stopped == .done)
        #expect(unbinds.count == 1)
        #expect(try unbinds.first?.decode(String.self, at: "id_server") == "id.example.org")
        #expect(try unbinds.first?.decode(String.self, at: "medium") == "email")
        #expect(try unbinds.first?.decode(String.self, at: "address") == "ada@example.org")
        #expect(identityRequests.isEmpty)
    }

    /// With an identity server chosen, removing an address and deactivating the account both name it in `id_server`,
    /// so the homeserver unbinds there, and the removal's unbind result reaches the outcome.
    @Test func removingAnAddressAndDeactivatingNameTheChosenIdentityServer() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        transport.answer(.post, "/_matrix/client/v3/account/3pid/delete", status: 200, body: #"{"id_server_unbind_result":"success"}"#)
        transport.answer(.post, "/_matrix/client/v3/account/deactivate", status: 200, body: #"{"id_server_unbind_result":"success"}"#)
        let contacts = open.session.settings.contacts
        let security = open.session.settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(open.session.surface.key))
        await contacts.refresh()
        let address = try Self.first(contacts.contacts)

        // Act
        let removed = await contacts.remove(address)
        let deactivated = await security.deactivate(erasure: .keepContent, consent: consent)
        let deletes = try Self.bodies(.post, "/_matrix/client/v3/account/3pid/delete", on: transport)
        let deactivations = try Self.bodies(.post, "/_matrix/client/v3/account/deactivate", on: transport)
        await open.close()

        // Assert
        #expect(removed == .done(unbind: .success))
        #expect(deactivated == .departed(.journalEntered(.loggingOut(.stoppingOwners), .identityServerUnbind(.success))))
        #expect(try deletes.map { try $0.decode(String.self, at: "id_server") } == ["id.example.org"])
        #expect(try deactivations.map { try $0.decode(String.self, at: "id_server") } == ["id.example.org"])
    }

    /// Settings' read of the address list, made as Settings opened, is held (a slow server); meanwhile the person removes
    /// the address, and the read made after the removal lands first with an empty list; then the held read lands. The list
    /// stays empty; without the order kept, the removed address was listed again.
    @Test func anOlderReadOfTheAddressesLandingLastIsDropped() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        transport.answer(.post, "/_matrix/client/v3/account/3pid/delete", status: 200, body: #"{"id_server_unbind_result":"success"}"#)
        let contacts = open.session.settings.contacts
        await contacts.refresh()
        let address = try Self.first(contacts.contacts)
        let held = HeldFirstPass()
        contacts.contactsRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let opening = open.scene.begin("test.contactsRefresh") { await contacts.refresh() }
        await open.scene.settle { held.gate.waiting == 1 }
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[]}"#)
        let removed = await contacts.remove(address)
        let afterRemoval = contacts.contacts

        // Act
        held.gate.release()
        _ = await open.scene.result(of: opening)
        let shown = contacts.contacts
        await open.close()

        // Assert
        #expect(removed == .done(unbind: .success))
        #expect(afterRemoval == .loaded([]), "\(afterRemoval)")
        #expect(shown == .loaded([]), "the list shows \(shown) after the address was removed")
    }

    /// The find-me lookup made as Settings opened is held after the identity server answered it (a slow answer, the
    /// lookup failing so the box is unknown); meanwhile the lookup made after the address was unbound lands, finding
    /// nobody; then the held one lands. The box stays unchecked; without the order kept, the older answer was shown again.
    @Test func anOlderFindMeLookupLandingLastIsDropped() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        transport.answer(.post, "/_matrix/identity/v2/validate/email/submitToken", status: 200, body: #"{"success":true}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/bind", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/identity/v2/hash_details", status: 200, body: #"{"algorithms":["sha256"],"lookup_pepper":"pepper"}"#)
        transport.answer(.post, "/_matrix/identity/v2/lookup", status: 500, body: #"{"errcode":"M_UNKNOWN","error":"busy"}"#)
        let contacts = open.session.settings.contacts
        let terms = CountedTerms()
        await contacts.refresh()
        let address = try Self.first(contacts.contacts)
        guard case .validating(let session) = await contacts.startFindMe(address, country: "GB", terms: terms) else {
            Issue.record("no validation session was opened")
            await open.close()
            return
        }
        let bound = await contacts.finishFindMe(session, code: "123456", terms: terms)
        let held = HeldFirstPass()
        contacts.findableRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let opening = open.scene.begin("test.findableLookup") { await contacts.readFindable() }
        await open.scene.settle { held.gate.waiting == 1 }
        transport.answer(.post, "/_matrix/identity/v2/lookup", status: 200, body: #"{"mappings":{}}"#)
        await contacts.readFindable()
        let afterTheNewer = contacts.findable[address.address]

        // Act
        held.gate.release()
        _ = await open.scene.result(of: opening)
        let shown = contacts.findable[address.address]
        await open.close()

        // Assert
        #expect(bound == .done)
        #expect(afterTheNewer == .notFound)
        #expect(shown == .notFound, "the box shows \(String(describing: shown)) after a newer lookup found nobody")
    }

    /// The user chose no identity server (`"base_url": null`): "Let people find me" is not offered, starting and stopping
    /// it say so, and nothing reaches an identity server or the homeserver's bind and unbind.
    @Test func findMeWithoutAChosenIdentityServerIsNotOfferedAndSendsNothing() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: #"{"base_url":null}"#)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        let contacts = open.session.settings.contacts
        await contacts.refresh()
        let address = try Self.first(contacts.contacts)

        // Act
        let started = await contacts.startFindMe(address, country: "GB", terms: CountedTerms())
        let stopped = await contacts.stopFindMe(address)
        let identityRequests = transport.paths(.post, prefix: "/_matrix/identity/")
        let bindings = transport.paths(.post, prefix: "/_matrix/client/v3/account/3pid/bind")
            + transport.paths(.post, prefix: "/_matrix/client/v3/account/3pid/unbind")
        await open.close()

        // Assert
        #expect(started == .notOffered(.noIdentityServer))
        #expect(stopped == .notOffered(.noIdentityServer))
        #expect(identityRequests.isEmpty)
        #expect(bindings.isEmpty)
    }

    /// The validation sheet is still open when the account's owner stops (the window closed): finishing with the typed
    /// code waits for an owner for `OwnerAccess.ownerWait` of the scene's clock, then is `ownerUnavailable`, and neither
    /// the code nor a bind is sent.
    @Test func findMeFinishedAfterTheOwnerStoppedIsOwnerUnavailableAndSendsNothing() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: Self.chosen, time: clock)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        Self.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: Self.listed(medium: "email", address: "ada@example.org"))
        transport.answer(.post, "/_matrix/identity/v2/validate/email/submitToken", status: 200, body: #"{"success":true}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/bind", status: 200, body: "{}")
        let contacts = open.session.settings.contacts
        let terms = CountedTerms()
        await contacts.refresh()
        let address = try Self.first(contacts.contacts)
        let started = await contacts.startFindMe(address, country: "GB", terms: terms)
        guard case .validating(let session) = started else {
            Issue.record("no validation session was opened: \(started)")
            await open.close()
            return
        }

        // Act
        await open.close()
        let finishing = open.scene.time.activity.root("test.finishFindMe") { await contacts.finishFindMe(session, code: "123456", terms: terms) }
        await open.scene.waitForSleeper(ahead: OwnerAccess.ownerWait)
        await clock.advance(by: OwnerAccess.ownerWait)
        let finished = await finishing.value
        let codes = transport.count(.post, "/_matrix/identity/v2/validate/email/submitToken")
        let binds = transport.count(.post, "/_matrix/client/v3/account/3pid/bind")

        // Assert
        #expect(finished == .ownerUnavailable)
        #expect(codes == 0)
        #expect(binds == 0)
    }

    /// The `m.identity_server` content of the user's choice.
    nonisolated static let chosen = #"{"base_url":"https://id.example.org"}"#

    /// Scripts the identity server's registration (the homeserver's OpenID token, then `/account/register`, which issues
    /// `id-token-1`) and its validation sessions, each answered `is-sid-1`.
    static func answerIdentityServer(on transport: HeldTransport) {
        transport.answer(
            .post, pathPrefix: "/_matrix/client/v3/user/", status: 200,
            body: #"{"access_token":"openid-1","token_type":"Bearer","matrix_server_name":"fabric.test","expires_in":3600}"#)
        transport.answer(.post, "/_matrix/identity/v2/account/register", status: 200, body: #"{"token":"id-token-1"}"#)
        transport.answer(.post, "/_matrix/identity/v2/validate/email/requestToken", status: 200, body: #"{"sid":"is-sid-1"}"#)
        transport.answer(.post, "/_matrix/identity/v2/validate/msisdn/requestToken", status: 200, body: #"{"sid":"is-sid-1"}"#)
    }

    /// The `GET /account/3pid` answer listing one validated address.
    static func listed(medium: String, address: String) -> String {
        #"{"threepids":[{"medium":"\#(medium)","address":"\#(address)","validated_at":1700000000000,"added_at":1700000000001}]}"#
    }

    /// The first listed address.
    static func first(_ list: ContactList) throws -> AccountContact {
        guard case .loaded(let contacts) = list, let first = contacts.first else {
            throw FindMeTestFailure.notListed(String(describing: list))
        }
        return first
    }

    /// The JSON bodies of the `method` requests to `path` the wire saw, in order.
    static func bodies(_ method: HTTPMethod, _ path: String, on transport: HeldTransport) throws -> [JSONView] {
        try transport.requests(method, path).map { try JSONDocument.parse($0.body).root }
    }
}

/// A terms sheet that accepts and counts how often it was asked; the scripted identity server asks for no terms.
final class CountedTerms: IdentityTermsPresenter {
    /// How often it was asked.
    private let count = Mutex(0)

    /// How often it was asked.
    var asked: Int {
        count.withLock { $0 }
    }

    /// Accepts, counting the request.
    func decide(_ request: IdentityTermsRequest) async -> IdentityTermsDecision {
        count.withLock { $0 += 1 }
        return .accept
    }
}

/// Why a find-me test could not go on.
enum FindMeTestFailure: Error {
    /// The list did not load an address.
    case notListed(String)
}
