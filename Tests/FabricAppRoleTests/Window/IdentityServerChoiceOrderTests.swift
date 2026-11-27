import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Server Settings' identity server pop-up when a choice is made while the check of an earlier one runs (DESIGN 3.24.4):
/// the later choice cancels the earlier check, and a check whose task was cancelled writes nothing, so the account's
/// `m.identity_server` is the last choice. Before, the earlier check went on and wrote its server over the later choice.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityServerChoiceOrderTests {
    /// The account data prefix the scene keeps.
    static let accountData = "/_matrix/client/v3/user/@me:fabric.test/account_data/"
    /// The identity server choice's document.
    static let identityServer = accountData + "m.identity_server"
    /// The checked server's `/hash_details`, the last step of its check.
    static let hashDetails = "/_matrix/identity/v2/hash_details"
    /// The server the earlier choice names.
    static let checked = "https://id.example.org"

    /// Other… with no server in use for finding the account: the sheet for typing a server is on the form in the same
    /// turn as the choice, as the pop-up closes, not a turn or more later when a task of the pane runs.
    @Test func otherOpensItsSheetInTheTurnItIsChosen() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let form = AccountFormModel(facts: try Self.formFacts()) { _ in }
        let pane = IdentityServerPane(
            settings: open.session.settings.identityServer, contacts: open.session.settings.contacts, form: { form },
            tasks: ModelTasks(census: open.scene.system.census), redraw: {})

        // Act
        pane.perform(.choose(.other))
        let sheet = form.identityServerSheet
        await open.close()

        // Assert
        #expect(sheet == .entering(problem: nil))
    }

    /// Choosing an identity server in Server Settings offers "Let people find me" on Account Information's addresses
    /// once the account data holds the choice, with no reopening (V1N-7: with a server chosen and an email and a phone
    /// listed, the card drew no box, even after Settings was opened again).
    @Test func choosingAServerOffersFindMeOnTheListedAddresses() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: #"{"base_url":null}"#)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        ContactFindMeCompositionTests.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/identity/v2", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/identity/v2/terms", status: 200, body: #"{"policies":{}}"#)
        transport.answer(.get, Self.hashDetails, status: 200, body: #"{"algorithms":["sha256"],"lookup_pepper":"pepper"}"#)
        transport.answer(.post, "/_matrix/identity/v2/lookup", status: 200, body: #"{"mappings":{}}"#)
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: ContactFindMeCompositionTests.listed(medium: "email", address: "ada@example.org"))
        transport.keepAccountData(.read, pathPrefix: Self.accountData)
        transport.keepAccountData(.write, pathPrefix: Self.accountData)
        let contacts = open.session.settings.contacts
        await contacts.refresh()
        let before = contacts.findMe
        let pane = IdentityServerPane(
            settings: open.session.settings.identityServer, contacts: contacts, form: { nil },
            tasks: ModelTasks(census: open.scene.system.census), redraw: {})

        // Act
        pane.perform(.use(Self.checked))
        await open.scene.settle { transport.count(.put, Self.identityServer) >= 1 }
        _ = await open.scene.rest()
        // The server's echo of the choice, as the next sync brings it.
        transport.answer(.get, "/_matrix/client/v3/sync", status: 200,
                         body: #"{"next_batch":"s9","account_data":{"events":[{"type":"m.identity_server","content":{"base_url":"\#(Self.checked)"}}]}}"#)
        await open.scene.settle { contacts.findMe != .noIdentityServer }
        _ = await open.scene.rest()
        let after = contacts.findMe
        await open.close()

        // Assert
        #expect(before == .noIdentityServer, "\(before)")
        #expect(after == .offered(try IdentityServerURL(validating: Self.checked)), "\(after)")
    }

    /// The person types a server whose check waits at its `/hash_details`, then chooses None: None is written, and the
    /// earlier check, answered afterwards, writes nothing.
    @Test func anEarlierChoicesCheckWritesNothingAfterNoneWasChosen() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        ContactFindMeCompositionTests.answerIdentityServer(on: transport)
        transport.answer(.get, "/_matrix/identity/v2", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/identity/v2/terms", status: 200, body: #"{"policies":{}}"#)
        transport.keepAccountData(.read, pathPrefix: Self.accountData)
        transport.keepAccountData(.write, pathPrefix: Self.accountData)
        transport.hold(.get, Self.hashDetails)
        let pane = IdentityServerPane(
            settings: open.session.settings.identityServer, contacts: open.session.settings.contacts, form: { nil },
            tasks: ModelTasks(census: open.scene.system.census), redraw: {})
        pane.perform(.use(Self.checked))
        await transport.waitForRequests(1, .get, prefix: Self.hashDetails)

        // Act
        pane.perform(.choose(.none))
        await open.scene.settle { transport.count(.put, Self.identityServer) >= 1 }
        transport.answerOnce(.get, Self.hashDetails, status: 200, body: #"{"algorithms":["sha256"],"lookup_pepper":"pepper"}"#)
        _ = await open.scene.rest()
        let writes = try ContactFindMeCompositionTests.bodies(.put, Self.identityServer, on: transport)
        await open.close()

        // Assert
        #expect(writes.count == 1)
        #expect(writes.compactMap { try? $0.decode(String.self, at: "base_url") } == [])
    }

    /// An unreadable roster keeps the selected server. Retry names the now-readable address before a write.
    @Test func unreadableAddressesKeepTheOldServerUntilTheCheckCanFinish() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: ContactFindMeCompositionTests.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        ContactFindMeCompositionTests.answerIdentityServer(on: transport)
        transport.answer(.get, "/.well-known/matrix/client", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
        transport.answer(.get, "/_matrix/identity/v2", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/identity/v2/terms", status: 200, body: #"{"policies":{}}"#)
        transport.keepAccountData(.read, pathPrefix: Self.accountData)
        transport.keepAccountData(.write, pathPrefix: Self.accountData)
        let addresses = "/_matrix/client/v3/account/3pid"
        let address = "noor@example.org"
        transport.answer(.get, addresses, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not available"}"#)
        let contacts = open.session.settings.contacts
        let form = AccountFormModel(facts: try Self.formFacts()) { _ in }
        let pane = IdentityServerPane(
            settings: open.session.settings.identityServer, contacts: contacts, form: { form },
            tasks: ModelTasks(census: open.scene.system.census), redraw: {})
        await open.scene.settled { await open.session.settings.identityServer.refresh() }
        #expect(pane.facts != nil, "the identity server row is \(open.session.settings.identityServer.offer)")
        let current = pane.facts?.current

        // Act
        pane.perform(.choose(.none))
        let checking = pane.facts?.addressCheck
        await open.scene.settle { pane.facts?.addressCheck == .unreadable || transport.count(.put, Self.identityServer) > 0 }
        let unreadable = pane.facts
        let writesBeforeRetry = transport.count(.put, Self.identityServer)
        transport.answer(.get, addresses, status: 200, body: #"{"threepids":[{"medium":"email","address":"noor@example.org","validated_at":1,"added_at":2}]}"#)
        pane.perform(.retryAddressCheck)
        await open.scene.settle { form.identityServerLeave != nil }
        let question = form.identityServerLeave
        let writesBeforeConsent = transport.count(.put, Self.identityServer)
        await open.close()

        // Assert
        #expect(checking == .checking && unreadable?.addressCheck == .unreadable)
        #expect(current != nil && unreadable?.current == current)
        #expect(writesBeforeRetry == 0 && writesBeforeConsent == 0)
        #expect(question?.addresses == [address])
    }

    /// A pending unbind holds the question. A refusal leaves only the uncompleted address for another attempt.
    @Test(arguments: [false, true])
    func leaveDoesNotDismissOrRepeatAnAddressDuringStops(disposed: Bool) async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"), identityServer: ContactFindMeCompositionTests.chosen)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let first = "noor@example.org"
        let second = "447700900123"
        let unbind = "/_matrix/client/v3/account/3pid/unbind"
        transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 200, body: #"{"threepids":[{"medium":"email","address":"noor@example.org","validated_at":1,"added_at":2},{"medium":"msisdn","address":"447700900123","validated_at":1,"added_at":2}]}"#)
        transport.hold(.post, unbind)
        transport.keepAccountData(.read, pathPrefix: Self.accountData)
        transport.keepAccountData(.write, pathPrefix: Self.accountData)
        let contacts = open.session.settings.contacts
        await contacts.refresh()
        let form = AccountFormModel(facts: try Self.formFacts()) { _ in }
        let pane = IdentityServerPane(
            settings: open.session.settings.identityServer, contacts: contacts, form: { form },
            tasks: ModelTasks(census: open.scene.system.census), redraw: {})
        pane.perform(.choose(.none))
        await open.scene.settle { form.identityServerLeave != nil }
        let question = try #require(form.identityServerLeave)
        pane.perform(.leave(stopping: question.addresses))
        await transport.waitForRequests(1, .post, prefix: unbind)

        // Act
        pane.perform(.stay)
        pane.perform(.choose(.other))
        pane.perform(.leave(stopping: question.addresses))
        let held = form.identityServerLeave?.stopping
        if disposed {
            pane.abandonLeave()
            form.showIdentityServerLeave(nil)
        }
        transport.answerOnce(.post, unbind, status: 200, body: #"{"id_server_unbind_result":"success"}"#)
        var partial: IdentityServerLeaveState?
        if !disposed {
            await transport.waitForRequests(2, .post, prefix: unbind)
            transport.answerOnce(.post, unbind, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"refused"}"#)
            await open.scene.settle { form.identityServerLeave?.problem != nil }
            partial = form.identityServerLeave
            pane.perform(.leave(stopping: question.addresses))
            await transport.waitForRequests(3, .post, prefix: unbind)
            transport.answerOnce(.post, unbind, status: 200, body: #"{"id_server_unbind_result":"success"}"#)
        }
        _ = await open.scene.rest()
        let writes = try ContactFindMeCompositionTests.bodies(.put, Self.identityServer, on: transport)
        let unbinds = try ContactFindMeCompositionTests.bodies(.post, unbind, on: transport).map { try $0.decode(String.self, at: "address") }
        let final = form.identityServerLeave
        await open.close()

        // Assert
        #expect(question.addresses == [first, second])
        #expect(held == true)
        #expect(final == nil)
        #expect(unbinds == (disposed ? [first] : [first, second, second]))
        #expect(partial?.stopped == (disposed ? nil : [first]))
        #expect(partial?.pendingAddresses == (disposed ? nil : [second]))
        #expect(writes.count == (disposed ? 0 : 1))
    }

    /// Facts of a form the pane draws into.
    static func formFacts() throws -> AccountFormFacts {
        AccountFormFacts(
            account: SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@me:fabric.test"), displayName: nil, access: .member),
            server: "fabric.test", displayName: "Me", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil, password: nil, signOut: true,
            createAccount: false, signOutAll: false, deactivate: false, photoEditable: true, hasPhoto: false, photo: nil, photoUploading: false)
    }
}
