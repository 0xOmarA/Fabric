import FabricAPI
import FabricComponents
import FabricCore
import FabricSync
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The support sheet's delayed read, usable contacts, and account-scoped retry outcomes.
@MainActor
struct ServerSupportSheetTests {
    /// The read holds C38's skeleton until 150 ms and keeps two contacts with the page.
    @Test func loadedDirectoryOffersEveryUsableContactAndDoesNotOpenItsPageAutomatically() async throws {
        // Arrange
        let time = ManualTimeSource()
        let admin = try UserId("@admin:example.org")
        let contacts = [
            SupportContact(role: .administrator, user: admin, email: "admin@example.org"),
            SupportContact(role: .security, user: nil, email: "security@example.org"),
        ]
        let page = "https://support.example.org/help"
        let document = ServerSupport(contacts: contacts + [SupportContact(role: .other("empty"), user: nil, email: nil)], page: page)
        let fixture = Fixture(time: time, responses: [.success(document)])
        let sheet = fixture.model(restriction: .suspended)

        // Act
        sheet.refresh()
        await time.advance(by: .milliseconds(149))
        let before = sheet.phase
        await time.advance(by: .milliseconds(1))
        let due = sheet.phase
        await time.advance(by: .milliseconds(850))
        let openedBeforeChoice = fixture.opened
        sheet.openPage()
        sheet.email("security@example.org")
        sheet.email("outside@example.org")
        sheet.contact(admin)

        // Assert
        #expect(before == .waiting && due == .loading && sheet.phase == .results)
        #expect(sheet.listing?.contacts == contacts)
        #expect(sheet.listing?.pageURL?.absoluteString == page)
        #expect(openedBeforeChoice.isEmpty)
        #expect(fixture.opened.map(\.absoluteString) == [page, "mailto:security@example.org"])
        #expect(fixture.messaged == [admin])
    }

    /// Offline uses the last usable document until a 404 clears it, and another failure remains retryable.
    @Test func retriesUseTheCachedContactsOnlyForOfflineAndDropThemOn404() async throws {
        // Arrange
        let time = ManualTimeSource()
        let admin = try UserId("@admin:example.org")
        let cached = ServerSupportListing(ServerSupport(
            contacts: [SupportContact(role: .administrator, user: admin, email: nil)],
            page: "http://support.example.org/help"))
        let fixture = Fixture(time: time, responses: [
            .failure(.connectivity(.noPath)), .failure(.rejected(.notFound, status: 404)),
            .failure(.connectivity(.noPath)), .failure(.serverUnavailable(status: 503)),
        ])
        let sheet = fixture.model(restriction: .locked, cached: cached)

        // Act
        var states: [SupportDirectoryPhase] = []
        var listings: [ServerSupportListing?] = []
        for _ in 0..<4 {
            sheet.refresh()
            await time.advance(by: .seconds(1))
            states.append(sheet.phase)
            listings.append(sheet.listing)
            sheet.contact(admin)
            sheet.openPage()
        }

        // Assert
        #expect(states == [.offlineCached, .empty, .offlineEmpty, .failed])
        #expect(listings == [cached, nil, nil, nil])
        #expect(fixture.reports == [.unknown, .absent, .unknown, .unknown])
        #expect(fixture.opened.isEmpty && fixture.messaged.isEmpty)
    }

    /// A non-HTTPS value remains visible as text and never becomes an account offer or opens a browser.
    @Test func unsupportedPageIsOnlyAnAddressToRead() async {
        // Arrange
        let time = ManualTimeSource()
        let page = "http://support.example.org/help"
        let fixture = Fixture(time: time, responses: [.success(ServerSupport(contacts: [], page: page))])
        let sheet = fixture.model(restriction: .locked)

        // Act
        sheet.refresh()
        await time.advance(by: .seconds(1))
        sheet.openPage()

        // Assert
        #expect(sheet.phase == .results && sheet.listing?.page == page && sheet.listing?.pageURL == nil)
        #expect(fixture.reports == [.absent] && fixture.opened.isEmpty)
    }

    /// Scripted outcomes with the support reader parked until the manual clock reaches one second.
    @MainActor
    private final class Fixture {
        /// The clock controlled by the test.
        let time: ManualTimeSource
        /// The server's successive answers.
        var responses: [Result<ServerSupport, NetworkFailure>]
        /// The explicit browser or email choices.
        var opened: [URL] = []
        /// The explicit Message choices.
        var messaged: [UserId] = []
        /// The offers and cache changes published back to the account.
        var reports: [ServerSupportDirectoryChange] = []

        /// Starts with a fresh test clock and an ordered response list.
        init(time: ManualTimeSource, responses: [Result<ServerSupport, NetworkFailure>]) {
            self.time = time
            self.responses = responses
        }

        /// Uses the kit-backed form with a test account and local callbacks.
        func model(restriction: AccountRestriction, cached: ServerSupportListing? = nil) -> ServerSupportSheetModel {
            ServerSupportSheetModel(
                server: "example.org", restriction: restriction, isGuest: false, cached: cached, time: time.timeSource,
                read: { () async throws(NetworkFailure) in
                    do {
                        try await self.time.continuous.sleep(for: .seconds(1))
                    } catch {
                        throw .cancelled
                    }
                    return try self.responses.removeFirst().get()
                },
                report: { self.reports.append($0) }, open: { self.opened.append($0) }, message: { self.messaged.append($0) })
        }
    }
}
