import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestTime
import Foundation
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The password page's one name field (DESIGN 3.22.5 "Account field"; `login.yaml`, `user_identifier.yaml`): a Matrix ID
/// sends `m.id.user`, an email address `m.id.thirdparty`, and a number (digits with the usual separators, with or without
/// a leading `+`) `m.id.phone` with the number as typed and the region pop-up's country, which starts at the Mac's
/// region as the composition injects it. A digits-only entry the server refuses carries the user-name hint.
@MainActor
struct PhoneSignInTests {
    /// The account the scripted completion would create.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The password server.
    nonisolated private static let passwordServer = AuthFixtures.legacyProfile([LoginFlow(type: .password)])
    /// A Mac set to the United States.
    nonisolated private static let unitedStates = PhoneRegion(code: "US")

    /// A sheet on the methods page of the password server, typed as `server`, whose pop-up starts at `region` and whose
    /// password sign-in answers through `script`.
    private static func sheet(region: PhoneRegion?, server: String = "example.org", script: ScriptedSignInBackend.Script = .init()) async
        -> PhoneHarness
    {
        var script = script
        script.discovery = { _ in .ready(passwordServer) }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(
            backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, time: ManualTimeSource().timeSource,
            region: region)
        model.submitServer(server)
        await model.settled()
        return PhoneHarness(model: model, backend: backend)
    }

    /// The identifier each entry was sent with, in order.
    private static func identifiers(sentFor entries: [String], by harness: PhoneHarness) async -> [UserIdentifier] {
        var sent: [UserIdentifier] = []
        for entry in entries {
            harness.model.signIn(user: entry, password: "secret")
            await harness.model.settled()
            if case .password(let identifier) = harness.backend.calls.last {
                sent.append(identifier)
            }
        }
        return sent
    }

    /// The `m.id.phone` identifier of `phone` dialled from `country`.
    nonisolated private static func phone(_ country: String, _ phone: String) -> UserIdentifier {
        .phone(country: country, phone: phone, extensions: JSONObject())
    }

    /// Each kind of entry sends its identifier: a national number and an international one go out as typed with the
    /// pop-up's country (the Mac's region until the user picks France), digits alone too, an email address as the
    /// canonical third-party identifier, and a Matrix ID, even of digits, as `m.id.user`.
    @Test func eachEntrySendsTheIdentifierItReadsAs() async throws {
        // Arrange
        let harness = await Self.sheet(region: Self.unitedStates)
        let entries = [" 07700 900123 ", "+44 7700 900123", "(555) 010.9999", "12345", "Ada@Example.org", "@12345:example.org", "ada"]

        // Act
        let asTheMac = await Self.identifiers(sentFor: entries, by: harness)
        harness.model.phoneRegion = PhoneRegion(code: "fr")
        let asFrance = await Self.identifiers(sentFor: ["07700 900123"], by: harness)

        // Assert
        #expect(
            asTheMac == [
                Self.phone("US", "07700 900123"), Self.phone("US", "+44 7700 900123"), Self.phone("US", "(555) 010.9999"),
                Self.phone("US", "12345"), .thirdParty(medium: "email", address: "ada@example.org", extensions: JSONObject()),
                .user("@12345:example.org"), .user("ada"),
            ])
        #expect(asFrance == [Self.phone("FR", "07700 900123")])
    }

    /// The region pop-up shows exactly while the field reads as a number: digits with spaces, hyphens, dots and
    /// parentheses, with or without a leading `+`; never for a name, a Matrix ID, an email address, a lone `+` or
    /// separators without a digit.
    @Test func regionPopUpShowsOnlyWhileTheFieldReadsAsANumber() {
        // Arrange
        let numbers = ["12345", "+44 7700 900123", " (555) 010-9999 ", "07700.900.123", "+1"]
        let others = ["", "ada", "+ada", "@12345:example.org", "ada@example.org", "+", "()-. ", "12345a", "1_2"]

        // Act
        let numberReadings = numbers.map(SignInIdentifier.readsAsNumber)
        let otherReadings = others.map(SignInIdentifier.readsAsNumber)

        // Assert
        #expect(numberReadings.allSatisfy { $0 })
        #expect(otherReadings.allSatisfy { !$0 })
    }

    /// A refused entry of digits alone carries the hint with the server's name, so the page can add "If 12345 is your
    /// user name, enter @12345:example.org instead."; a refused `+` number, name or Matrix ID gets the plain sentence.
    @Test func refusedDigitsOnlyEntryCarriesTheUserNameHint() async throws {
        // Arrange
        let harness = await Self.sheet(region: Self.unitedStates)
        var notices: [SignInNotice?] = []

        // Act
        for entry in [" 12345 ", "+12345", "@12345:example.org", "ada"] {
            harness.model.signIn(user: entry, password: "wrong")
            await harness.model.settled()
            if case .choosing(_, let notice) = harness.model.state {
                notices.append(notice)
            }
        }

        // Assert
        let hint = UserNameHint(entry: "12345", serverName: "example.org")
        #expect(notices == [.wrongCredentialsForNumber(hint), .wrongCredentials, .wrongCredentials, .wrongCredentials])
        #expect(hint.matrixID == "@12345:example.org")
        #expect(
            AuthCopy.notice(.wrongCredentialsForNumber(hint))
                == "The user name or password is not right. If 12345 is your user name, enter @12345:example.org instead.")
    }

    /// The hint names the server the user typed: the server of a typed Matrix ID, or the host and port of a typed address.
    @Test func userNameHintNamesTheServerAsTyped() async throws {
        // Arrange
        let byAddress = await Self.sheet(region: Self.unitedStates, server: "https://matrix.example.org:8448")
        let byMatrixID = await Self.sheet(region: Self.unitedStates, server: "@ada:example.com")

        // Act
        byAddress.model.signIn(user: "12345", password: "wrong")
        byMatrixID.model.signIn(user: "12345", password: "wrong")
        await byAddress.model.settled()
        await byMatrixID.model.settled()

        // Assert
        guard case .choosing(_, let addressNotice) = byAddress.model.state, case .choosing(_, let idNotice) = byMatrixID.model.state else {
            Issue.record("a sheet left the methods page")
            return
        }
        #expect(addressNotice == .wrongCredentialsForNumber(UserNameHint(entry: "12345", serverName: "matrix.example.org:8448")))
        #expect(idNotice == .wrongCredentialsForNumber(UserNameHint(entry: "12345", serverName: "example.com")))
    }

    /// On a Mac that names no region a number is not sent until the pop-up has one: the page asks for the country, and
    /// once it is chosen the number goes out with it. Names and email addresses never need it.
    @Test func numberWithNoRegionChosenAsksForOneAndSendsNothing() async throws {
        // Arrange
        let harness = await Self.sheet(region: nil)

        // Act
        harness.model.signIn(user: "07700 900123", password: "secret")
        let asked = harness.model.state
        let callsWhileAsking = harness.backend.calls.count
        let others = await Self.identifiers(sentFor: ["ada", "ada@example.org"], by: harness)
        harness.model.phoneRegion = PhoneRegion(code: "GB")
        let chosen = await Self.identifiers(sentFor: ["07700 900123"], by: harness)

        // Assert
        guard case .choosing(_, let notice) = asked else {
            Issue.record("the methods page was not shown: \(asked)")
            return
        }
        #expect(notice == .phoneRegionNeeded)
        #expect(callsWhileAsking == 1)
        #expect(others == [.user("ada"), .thirdParty(medium: "email", address: "ada@example.org", extensions: JSONObject())])
        #expect(chosen == [Self.phone("GB", "07700 900123")])
        #expect(PhoneRegion(code: "001") == nil)
        #expect(PhoneRegion(Locale(identifier: "en_US"))?.code == "US")
    }
}

/// A sign-in sheet and its scripted backend.
@MainActor
private struct PhoneHarness {
    /// The sheet.
    let model: SignInModel
    /// The backend.
    let backend: ScriptedSignInBackend
}
