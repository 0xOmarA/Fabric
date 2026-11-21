import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricE2EE
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The support document read through the process's own coordinator (`support.yaml`; DC 9.9): the account's directory
/// reader, built as `AccountSurface` builds it, asks `/.well-known/matrix/support` of the hostname of the user's server
/// name, not of the client API base URL the account is registered with, and sends it without the account's token.
///
/// The scene's account is `@me:fabric.test` on the base URL `https://offline.invalid`, the shape of a delegated server;
/// the wire records each URL and credential exactly as the coordinator built them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SupportContactsCompositionTests {
    /// The support read goes to `https://fabric.test/.well-known/matrix/support` with no `Authorization`, and the
    /// contacts it answers come back.
    @Test func supportIsReadAnonymouslyFromTheServerNameHost() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 0)
        open.scene.transport.answer(
            .get, "/.well-known/matrix/support", status: 200,
            body: #"{"contacts":[{"email_address":"admin@fabric.test","role":"m.role.admin"}]}"#)
        let sender = try #require(open.composition.process?.environment.network.sender)
        let device = OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key)
        let reader = DirectoryReader(device: device, sender: sender)

        // Act
        let support = try await reader.supportContacts()
        let urls = open.scene.transport.urls.filter { $0.hasSuffix("/.well-known/matrix/support") }
        let credentials = open.scene.transport.requests(.get, "/.well-known/matrix/support").map(\.authorization)
        await open.close()

        // Assert
        #expect(support.contacts == [SupportContact(role: .administrator, user: nil, email: "admin@fabric.test")])
        #expect(urls == ["https://fabric.test/.well-known/matrix/support"])
        #expect(credentials == [.none])
    }

    /// Two support contacts and the page offered beside them.
    private static let directoryWithPage = #"{"contacts":[{"email_address":"admin@example.org","role":"m.role.admin"},{"email_address":"security@example.org","role":"m.role.security"}],"support_page":"https://support.example.org/help"}"#

    /// The answer that makes the locked page offer a support action.
    private static let lockedSupportDocument = #"{"contacts":[{"email_address":"admin@example.org","role":"m.role.admin"}],"support_page":"https://support.example.org/help"}"#

    /// The same read updates a permanent locked page and its button opens the same account's contact sheet.
    @Test func lockedPageGainsItsSupportActionWhenTheAccountOfferArrives() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 0)
        let path = "/.well-known/matrix/support"
        open.scene.transport.hold(.get, path)
        let process = try #require(open.composition.process)
        let window = open.window
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked && open.scene.transport.count(.get, path) == 1 }
        let unknown = (window.lockedSlots.views?.pane as? FullPageStateView)?.buttons.map(\.title)

        // Act
        open.scene.transport.answerOnce(.get, path, status: 200, body: Self.lockedSupportDocument)
        await open.scene.settle { (window.lockedSlots.views?.pane as? FullPageStateView)?.primary != nil }
        let page = try #require(window.lockedSlots.views?.pane as? FullPageStateView)
        let action = page.buttons.map(\.title)
        page.primary?.performClick(nil)
        open.scene.transport.answerOnce(.get, path, status: 200, body: Self.lockedSupportDocument)
        await open.scene.settle {
            guard case .serverSupport(let model)? = window.form?.kind else {
                return false
            }
            return model.listing?.contacts.count == 1
        }
        let form = window.form?.account
        guard case .serverSupport(let model)? = window.form?.kind else {
            Issue.record("The locked page action did not open the support sheet")
            await open.close()
            return
        }
        model.refresh()
        open.scene.transport.answerOnce(.get, path, status: 404, body: "{}")
        await open.scene.settle { model.phase == .empty }
        let absent = (window.lockedSlots.views?.pane as? FullPageStateView)?.buttons.map(\.title)
        let names = open.scene.prompts.alerts.map(\.title)
        await open.close()

        // Assert
        #expect(unknown == [] && absent == [])
        #expect(action == ["Contact Server Support…"])
        #expect(form == open.account.key)
        #expect(names == ["Account Locked"])
    }

    /// The restriction alert opens a sheet in its own account with every contact, plus the support page.
    @Test func alertOpensTheWholeSupportDirectory() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 0)
        let path = "/.well-known/matrix/support"
        open.scene.transport.answer(.get, path, status: 200, body: Self.directoryWithPage)
        open.scene.prompts.alertAnswer = .contactServerSupport
        let process = try #require(open.composition.process)
        let window = open.window

        // Act
        process.restrictions.apply(.restricted(open.account.key, .suspended, reason: nil))
        await open.scene.settle {
            guard case .serverSupport(let model)? = window.form?.kind else {
                return false
            }
            return model.listing != nil
        }
        let form = window.form?.account
        guard case .serverSupport(let model)? = window.form?.kind else {
            Issue.record("The restriction alert did not open the support sheet")
            await open.close()
            return
        }
        let emails = model.listing?.contacts.compactMap(\.email)
        let page = model.listing?.pageURL?.host
        let buttons = open.scene.prompts.alerts.first?.buttons
        await open.close()

        // Assert
        #expect(form == open.account.key)
        #expect(emails == ["admin@example.org", "security@example.org"] && page == "support.example.org")
        #expect(buttons == [.contactServerSupport, .ok])
    }

    /// A current scope ends either with recovery or with another account taking its place.
    enum Superseding: Sendable, CaseIterable, Equatable {
        /// The same account becomes unrestricted.
        case lift
        /// The window switches accounts while the read is pending.
        case switchAccount
    }

    /// A stale directory answer shows no alert. A later current read is allowed to show exactly one.
    @Test(arguments: Superseding.allCases)
    func staleSupportLookupDoesNotShowAnAlert(_ superseding: Superseding) async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let process = try #require(open.composition.process)
        let account = open.account.key
        let path = "/.well-known/matrix/support"
        let document = #"{"contacts":[{"email_address":"admin@example.org","role":"m.role.admin"}]}"#
        open.scene.transport.hold(.get, path)
        process.restrictions.apply(.restricted(account, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked && open.scene.transport.count(.get, path) == 1 }

        // Act
        switch superseding {
        case .lift:
            process.restrictions.apply(.lifted(account))
            await open.scene.settle { window.lockedSlots.state == .active }
        case .switchAccount:
            try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        }
        open.scene.transport.answerOnce(.get, path, status: 200, body: document)
        _ = await open.scene.rest()
        let stale = open.scene.prompts.alerts
        let inScope = window.session?.surface.key
        switch superseding {
        case .lift:
            process.restrictions.apply(.restricted(account, .locked, reason: nil))
        case .switchAccount:
            try await WindowAccountSwitchTests.choose(account, in: open)
        }
        open.scene.transport.answerOnce(.get, path, status: 200, body: document)
        await open.scene.settle { open.scene.prompts.alerts.count == 1 }
        window.windowHealth.refresh()
        _ = await open.scene.rest()
        let current = open.scene.prompts.alerts
        let reads = open.scene.transport.count(.get, path)
        await open.close()

        // Assert
        #expect(stale.isEmpty)
        #expect(inScope == (superseding == .lift ? account : AppScene.secondAccount))
        #expect(current.map(\.title) == ["Account Locked"])
        #expect(current.first?.buttons == [.contactServerSupport, .ok])
        #expect(reads == 2)
    }
}
