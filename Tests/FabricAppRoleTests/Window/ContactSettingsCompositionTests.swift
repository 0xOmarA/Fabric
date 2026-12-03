import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Settings' email and phone and "Show when I'm online" through the composed window (R165, R095; DESIGN 3.24.2): the
/// shown account's `AccountSettings` from the app's composition, its operations in the account's owner and its requests
/// on a scripted homeserver. An address is added by its code or its link, removed with the identity server's unbind
/// result, and nothing is sent where the server withholds the change; the presence choice is recorded for the owner.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ContactSettingsCompositionTests {
    /// On an OAuth server, adding and removing an address open the account page's `org.matrix.profile` link, and no
    /// `/account/3pid` request is sent.
    @Test func oauthAccountContactsOpenTheAccountPage() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.oauth(AccountSecurityCompositionTests.metadata(actions: ["org.matrix.profile"])))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let settings = open.session.settings
        let opened = OpenedPages()
        settings.openPage = { opened.record($0) }

        // Act
        let added = await open.scene.settled { await settings.contacts.add(.email("ada@example.org")) }
        let writes = transport.paths(.post, prefix: "/_matrix/client/v3/account/3pid")
        await open.close()

        // Assert
        let link = try #require(URL(string: "https://offline.invalid/manage?action=org.matrix.profile"))
        #expect(added == .openedAccountPage(link))
        #expect(opened.pages == [link])
        #expect(writes.isEmpty)
    }

    /// `m.3pid_changes` disabled on a legacy server: adding is refused with the capability, "Let people find me" is not
    /// offered, and no `/account/3pid` request is sent.
    @Test func threePidChangesDisabledRefusesContactChangesWithoutRequests() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: #"{"m.3pid_changes":{"enabled":false}}"#))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let contacts = open.session.settings.contacts

        // Act
        let number = try PhoneNumber(country: "GB", number: "07700900123")
        let added = await open.scene.settled { await contacts.add(.phone(number)) }
        let findMe = contacts.findMe
        let writes = transport.paths(.post, prefix: "/_matrix/client/v3/account/3pid")
        await open.close()

        // Assert
        #expect(added == .notPermittedByServer(.capability(.threePidChanges)))
        #expect(findMe == .notOffered(.capability(.threePidChanges)))
        #expect(writes.isEmpty)
    }

    /// A phone number whose token answer names a `submit_url`: the code page is asked for, the typed code goes there
    /// byte for byte, the validated number is added through the owner and listed afterwards.
    @Test func addingAPhoneNumberAsksForTheCodeAndSubmitsItToSubmitURL() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/account/3pid/msisdn/requestToken", status: 200,
            body: #"{"sid":"phone-session","submit_url":"\#(Self.submitURL)"}"#)
        transport.answer(.post, "/_matrix/client/unstable/add_threepid/msisdn/submit_token", status: 200, body: #"{"success":true}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/add", status: 200, body: "{}")
        transport.answer(
            .get, "/_matrix/client/v3/account/3pid", status: 200,
            body: #"{"threepids":[{"medium":"msisdn","address":"447700900123","validated_at":1700000000000,"added_at":1700000000001}]}"#,
            onceStarted: .post, "/_matrix/client/v3/account/3pid/add")
        let contacts = open.session.settings.contacts

        // Act
        let number = try PhoneNumber(country: "GB", number: "07700900123")
        let started = await open.scene.settled { await contacts.add(.phone(number)) }
        guard case .enterCode(let pending) = started else {
            Issue.record("the code page was not asked for: \(started)")
            await open.close()
            return
        }
        let submitted = await open.scene.settled { await contacts.enterCode(" 12 34 ", for: pending) }
        let finished = await open.scene.settled { await contacts.finishAdding(pending) }
        let listed = contacts.contacts
        let codes = try transport.requests(.post, "/_matrix/client/unstable/add_threepid/msisdn/submit_token").map {
            try JSONDocument.parse($0.body).root.decode(String.self, at: "token")
        }
        let adds = try transport.requests(.post, "/_matrix/client/v3/account/3pid/add").map { try JSONDocument.parse($0.body).root.decode(String.self, at: "sid") }
        await open.close()

        // Assert
        #expect(submitted == .submitted(.validated))
        #expect(codes == [" 12 34 "])
        #expect(finished == .done(unbind: nil))
        #expect(adds == ["phone-session"])
        guard case .loaded(let numbers) = listed else {
            Issue.record("the list was not read: \(listed)")
            return
        }
        #expect(numbers.map(\.address) == ["447700900123"])
    }

    /// Mistake: a code that cannot go anywhere answered "Fabric couldn't add this address. Try again." (B21's phone,
    /// 2026-11-28): a `submit_url` on a server Fabric does not send codes to says the server asked for another server and
    /// that nothing was sent, and sends nothing; a submission the server limits says to wait. Neither offers the generic
    /// try-again line.
    @Test(arguments: [false, true])
    func aCodeThatCannotBeCheckedSaysWhy(limited: Bool) async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let code = "/_matrix/client/unstable/add_threepid/msisdn/submit_token"
        let submitURL = limited ? Self.submitURL : "https://elsewhere.invalid/_matrix/identity/api/v1/validate/msisdn/submitToken"
        transport.answer(.post, "/_matrix/client/v3/account/3pid/msisdn/requestToken", status: 200, body: #"{"sid":"phone-session","submit_url":"\#(submitURL)"}"#)
        transport.answer(.post, code, status: 429, body: #"{"errcode":"M_LIMIT_EXCEEDED","error":"too many"}"#)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[]}"#)
        let key = open.account.key
        let pane = SettingsPane.account(key, tab: .accountInformation)
        open.window.openSettings(pane)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: pane)
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.addsContacts }
        form.perform(.addContact(.phone))
        form.perform(.submitContact(.phone(country: "GB", number: "07700900123")))
        await open.scene.settle { if case .enterCode = form.contactSheet { true } else { false } }
        guard case .enterCode(.phone, let address, _) = form.contactSheet else {
            Issue.record("The server's code challenge did not open.")
            await open.close()
            return
        }

        // Act
        form.perform(.submitContactCode("1234"))
        await open.scene.settle { if case .enterCode(_, _, .some) = form.contactSheet { true } else { false } }
        let after = form.contactSheet
        let sends = transport.count(.post, code)
        await open.close()

        // Assert
        let server = open.account.userId.server.rawValue
        let sentence = limited ? AccountFormCopy.codeAttemptsLimited(server) : AccountFormCopy.codeAddressUntrusted(server)
        #expect(after == .enterCode(.phone, address: address, problem: sentence))
        #expect(sends == (limited ? 1 : 0))
    }

    /// A refused final save stays on the confirmed code. A cancelled authentication retries only the add.
    @Test(arguments: [false, true])
    func finalAddPreservesTheCodeRouteAndOnlyRetriesTheAdd(cancelAuthentication: Bool) async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let token = "/_matrix/client/v3/account/3pid/msisdn/requestToken"
        let code = "/_matrix/client/unstable/add_threepid/msisdn/submit_token"
        let add = "/_matrix/client/v3/account/3pid/add"
        transport.answer(.post, token, status: 200, body: #"{"sid":"phone-session","submit_url":"\#(Self.submitURL)"}"#)
        transport.answer(.post, code, status: 200, body: #"{"success":true}"#)
        transport.answer(.post, add, status: 200, body: "{}")
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[]}"#)
        if cancelAuthentication {
            transport.answerOnce(.post, add, status: 401, body: SettingsCompositionTests.passwordChallenge)
        } else {
            transport.answerOnce(.post, add, status: 400, body: #"{"errcode":"M_THREEPID_DENIED","error":"address denied"}"#)
        }
        let key = open.account.key
        let pane = SettingsPane.account(key, tab: .accountInformation)
        open.window.openSettings(pane)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: pane)
        let form = try #require(panes.accountModels(key)?.form)
        let stages = open.session.settings.stages
        await open.scene.settle { form.facts.addsContacts }
        form.perform(.addContact(.phone))
        form.perform(.submitContact(.phone(country: "GB", number: "07700900123")))
        await open.scene.settle { if case .enterCode = form.contactSheet { true } else { false } }
        guard case .enterCode(.phone, let address, _) = form.contactSheet else {
            Issue.record("The server's code challenge did not open.")
            await open.close()
            return
        }

        // Act
        form.perform(.submitContactCode("1234"))
        let checking = form.contactSheet
        if cancelAuthentication {
            await open.scene.settle { if case .asking = stages.state { true } else { false } }
            stages.cancel()
        }
        await open.scene.settle { if case .verifiedCode = form.contactSheet { true } else { false } }
        let held = form.contactSheet
        form.perform(.submitContactCode("1234"))
        form.perform(.finishContact)
        if cancelAuthentication {
            await open.scene.settle { form.contactSheet == nil }
        }
        let after = form.contactSheet
        let sends = transport.count(.post, code)
        let receipts = try transport.requests(.post, add).map { try JSONDocument.parse($0.body).root.decode(String.self, at: "sid") }
        await open.close()

        // Assert
        let sentence = cancelAuthentication ? AccountFormCopy.addingAddressCancelled : AccountFormCopy.addressDenied(open.account.userId.server.rawValue)
        #expect(checking == .verifying(.phone, address: address))
        #expect(held == .verifiedCode(.phone, address: address, problem: sentence, canRetry: cancelAuthentication))
        #expect(after == (cancelAuthentication ? nil : held))
        #expect(sends == 1)
        #expect(receipts == Array(repeating: "phone-session", count: cancelAuthentication ? 2 : 1))
    }

    /// An email whose token answer names no `submit_url` waits for the link: Resend keeps the client secret with the next
    /// `send_attempt`, finishing before the server validated it is `notValidatedYet` and keeps the session, and the next
    /// try adds it.
    @Test func addingAnEmailWithoutSubmitURLWaitsForTheLink() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/account/3pid/email/requestToken", status: 200, body: #"{"sid":"mail-session"}"#)
        transport.answerOnce(.post, "/_matrix/client/v3/account/3pid/add", status: 400, body: #"{"errcode":"M_THREEPID_AUTH_FAILED","error":"not validated"}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/add", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[]}"#)
        let contacts = open.session.settings.contacts

        // Act
        let started = await open.scene.settled { await contacts.add(.email("ada@example.org")) }
        guard case .followTheLink(let pending) = started else {
            Issue.record("the link page was not asked for: \(started)")
            await open.close()
            return
        }
        let resent = await open.scene.settled { await contacts.resend(pending) }
        let early = await open.scene.settled { await contacts.finishAdding(pending) }
        let later = await open.scene.settled { await contacts.finishAdding(pending) }
        let tokens = try transport.requests(.post, "/_matrix/client/v3/account/3pid/email/requestToken").map { try JSONDocument.parse($0.body).root }
        let adds = transport.count(.post, "/_matrix/client/v3/account/3pid/add")
        await open.close()

        // Assert
        guard case .followTheLink(let again) = resent else {
            Issue.record("the resend did not keep the link page: \(resent)")
            return
        }
        #expect(again.sendAttempt == 2)
        #expect(try tokens.map { try $0.decode(Int64.self, at: "send_attempt") } == [1, 2])
        #expect(Set(try tokens.map { try $0.decode(String.self, at: "client_secret") }).count == 1)
        #expect(early == .notValidatedYet)
        #expect(later == .done(unbind: nil))
        #expect(adds == 2)
    }

    /// Removing an address sends `delete3pidFromAccount` without `id_server` while no identity server is chosen, and the
    /// answer's `no-support` unbind result reaches the outcome.
    @Test func removingAnAddressReportsTheIdentityServersUnbind() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(
            .get, "/_matrix/client/v3/account/3pid", status: 200,
            body: #"{"threepids":[{"medium":"email","address":"ada@example.org","validated_at":1700000000000,"added_at":1700000000001}]}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/delete", status: 200, body: #"{"id_server_unbind_result":"no-support"}"#)
        let contacts = open.session.settings.contacts
        await open.scene.settled { await contacts.refresh() }
        guard case .loaded(let listed) = contacts.contacts, let address = listed.first else {
            Issue.record("the list was not read: \(contacts.contacts)")
            await open.close()
            return
        }

        // Act
        let removed = await open.scene.settled { await contacts.remove(address) }
        let bodies = try transport.requests(.post, "/_matrix/client/v3/account/3pid/delete").map { try JSONDocument.parse($0.body).root }
        await open.close()

        // Assert
        #expect(removed == .done(unbind: .noSupport))
        #expect(bodies.count == 1)
        #expect(try bodies.first?.decode(String.self, at: "address") == "ada@example.org")
        #expect(try bodies.first?.decode(String.self, at: "medium") == "email")
        #expect(bodies.first?["id_server"] == nil)
    }

    /// Account Information draws a remove button on each listed address where the server lets the account change its
    /// addresses; pressing it asks "Remove ada@example.org?" on the Settings window, and once confirmed the address is
    /// removed with `delete3pidFromAccount`, and the identity server's `no-support` unbind is said under the card.
    ///
    /// Weaker oracle: tuwunel refuses every change of an account's addresses (`m.3pid_changes` off), so the scripted
    /// homeserver answers here and the oracle is the request the window's button sent, not a server's list.
    @Test func removeButtonOfAListedAddressAsksThenRemovesIt() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(
            .get, "/_matrix/client/v3/account/3pid", status: 200,
            body: #"{"threepids":[{"medium":"email","address":"ada@example.org","validated_at":1700000000000,"added_at":1700000000001}]}"#)
        transport.answer(.post, "/_matrix/client/v3/account/3pid/delete", status: 200, body: #"{"id_server_unbind_result":"no-support"}"#)
        let key = open.account.key
        let pane = SettingsPane.account(key, tab: .accountInformation)
        open.window.openSettings(pane)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: pane)
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.removesContacts && form.facts.contacts == .listed(["ada@example.org"], kinds: ["ada@example.org": .email]) }
        let offered = form.facts.removesContacts
        open.scene.prompts.confirmation = .confirmed

        // Act
        form.perform(.removeContact("ada@example.org"))
        await open.scene.settle { form.facts.failure(of: .contacts) != nil }
        let bodies = try transport.requests(.post, "/_matrix/client/v3/account/3pid/delete").map { try JSONDocument.parse($0.body).root }
        let asked = open.scene.prompts.confirmations.map(\.message)
        let line = form.facts.failure(of: .contacts)?.sentence
        await open.close()

        // Assert
        #expect(offered)
        #expect(asked == [L10n.contactRemoveQuestion(address: "ada@example.org")])
        #expect(bodies.count == 1)
        #expect(try bodies.first?.decode(String.self, at: "address") == "ada@example.org")
        #expect(line == L10n.contactMayStillBeLinked(address: "ada@example.org"))
    }

    /// Without `m.3pid_changes` the listed addresses have no remove button.
    @Test func addressesHaveNoRemoveButtonWhereTheServerForbidsChanges() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: #"{"m.3pid_changes":{"enabled":false}}"#))
        await open.waitUntilOwned()
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/account/3pid", status: 200,
            body: #"{"threepids":[{"medium":"email","address":"ada@example.org","validated_at":1700000000000,"added_at":1700000000001}]}"#)
        let key = open.account.key
        let pane = SettingsPane.account(key, tab: .accountInformation)

        // Act
        open.window.openSettings(pane)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: pane)
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.contacts == .listed(["ada@example.org"], kinds: ["ada@example.org": .email]) }
        let facts = form.facts
        await open.close()

        // Assert
        #expect(facts.contacts == .listed(["ada@example.org"], kinds: ["ada@example.org": .email]))
        #expect(!facts.removesContacts)
    }

    /// "Show when I'm online" reads the stored choice (shown until the user chooses), records `offline` for the owner
    /// when turned off, for a full account and a guest alike, and a setting built afterwards reads the stored `offline`.
    @Test(arguments: [TokenAccess.member, TokenAccess.guest])
    func presenceTurnedOffIsStoredAndReadBack(_ access: TokenAccess) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: access)
        await open.waitUntilOwned()
        let surface = open.session.surface
        let presence = open.session.settings.presence
        await open.scene.settle { presence.showOnline != .notRead }
        let before = presence.showOnline

        // Act
        let recorded = await open.scene.settled { await presence.setShowOnline(false) }
        let readers = surface.readers
        let stored = await open.scene.committed(feed: surface.feed) { () async -> OwnPresence? in
            let chosen = await Self.chosenPresence(in: readers)
            return chosen == .offline ? chosen : nil
        }
        let reread = PresenceSetting(readers: surface.readers, feed: surface.feed, commands: surface.commands)
        reread.startFollowing()
        await open.scene.settle { reread.showOnline != .notRead }
        let shown = reread.showOnline
        await open.close()

        // Assert
        #expect(before == .shown)
        #expect(recorded == .recorded)
        #expect(stored == .offline)
        #expect(shown == .hidden)
    }

    /// Where the scripted homeserver takes a texted code.
    nonisolated static let submitURL = "https://offline.invalid/_matrix/client/unstable/add_threepid/msisdn/submit_token"

    /// The presence the account's store holds as the user's choice; none when it cannot be read.
    nonisolated static func chosenPresence(in readers: ReaderPool) async -> OwnPresence? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> OwnPresence in try PresenceOutbox.chosen(in: snapshot) }.value
        } catch {
            return nil
        }
    }
}
