import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricTestTime
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The identity provider pictures of the methods page (owner decision 16, answer 1; DESIGN 3.22.5): each provider's
/// `icon` is fetched once per server while the sheet is open and leads its button once decoded; a provider without an
/// `icon` (whatever its `brand`), a failed fetch, bytes that are no image and a fetch with no answer within 5 s leave the
/// name alone. Time is the test's `ManualTimeSource`.
@MainActor
struct ProviderPictureTests {
    /// The account the scripted completion would create.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The icon of the first provider.
    nonisolated private static let gitlabIcon = try! MxcUri("mxc://example.org/gitlab")
    /// The icon of the second provider.
    nonisolated private static let forgeIcon = try! MxcUri("mxc://example.org/forge")
    /// A server with three providers: one with an icon, one with a brand and no icon, one with another icon.
    nonisolated private static let ssoServer = AuthFixtures.legacyProfile([
        LoginFlow(
            type: .sso,
            identityProviders: [
                IdentityProvider(id: "gitlab", name: UserText("GitLab"), icon: gitlabIcon),
                IdentityProvider(id: "github", name: UserText("GitHub"), brand: "github"),
                IdentityProvider(id: "forge", name: UserText("Forge"), icon: forgeIcon, brand: "gitlab"),
            ])
    ])
    /// The three providers' choices.
    nonisolated private static let gitlab = SingleSignOnChoice.provider(id: "gitlab", name: UserText("GitLab"))
    /// The provider with a brand and no icon.
    nonisolated private static let github = SingleSignOnChoice.provider(id: "github", name: UserText("GitHub"))
    /// The provider with an icon and a brand.
    nonisolated private static let forge = SingleSignOnChoice.provider(id: "forge", name: UserText("Forge"))

    /// A sheet over a backend whose discovery finds the SSO server and whose picture fetches answer through `icon`.
    private static func sheet(time: ManualTimeSource, icon: @escaping @Sendable (MxcUri) async -> IdentityProviderIconFetch) -> PictureHarness {
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(ssoServer) }
        script.providerIcon = icon
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, time: time.timeSource)
        return PictureHarness(model: model, backend: backend)
    }

    /// The methods shown in `state`, if any.
    private static func options(of state: SignInState) -> SignInOptions? {
        if case .choosing(let options, _) = state {
            return options
        }
        return nil
    }

    /// The bytes of a 4 by 4 pixel, 24-bit BMP, which ImageIO decodes as any picture a server could send.
    nonisolated private static func picture() -> [UInt8] {
        let side = 4
        let rowBytes = side * 3
        let littleEndian = { (value: Int) -> [UInt8] in [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) } }
        let header =
            Array("BM".utf8) + littleEndian(54 + rowBytes * side) + littleEndian(0) + littleEndian(54) + littleEndian(40)
            + littleEndian(side) + littleEndian(side) + [1, 0, 24, 0] + littleEndian(0) + littleEndian(rowBytes * side)
            + littleEndian(2_835) + littleEndian(2_835) + littleEndian(0) + littleEndian(0)
        return header + [UInt8](repeating: 0x80, count: rowBytes * side)
    }

    /// A provider whose icon answers with an image gets the decoded picture; a provider with a brand and no icon is
    /// never fetched and keeps the name alone (no logo is drawn from `brand`); an icon whose fetch fails or answers
    /// bytes that are no image leaves the name alone too.
    @Test func eachProviderShowsItsFetchedPictureOrTheNameAlone() async throws {
        // Arrange
        let time = ManualTimeSource()
        let image = Self.picture()
        let fetched = Self.sheet(time: time) { icon in icon == Self.gitlabIcon ? .fetched(image) : .unavailable }
        let garbled = Self.sheet(time: time) { _ in .fetched(Array("not an image".utf8)) }

        // Act
        fetched.model.submitServer("example.org")
        garbled.model.submitServer("example.org")
        await fetched.model.settled()
        await garbled.model.settled()

        // Assert
        let page = try #require(Self.options(of: fetched.model.state))
        let garbledPage = try #require(Self.options(of: garbled.model.state))
        let picture = try #require(page.picture(of: Self.gitlab).image)
        #expect(picture.pixelSize.width == 4)
        #expect(page.picture(of: Self.github) == .nameAlone)
        #expect(page.picture(of: Self.forge) == .nameAlone)
        #expect(garbledPage.picture(of: Self.gitlab) == .nameAlone)
        #expect(page.picturesToFetch.isEmpty)
        #expect(Set(fetched.backend.iconFetches) == [Self.gitlabIcon, Self.forgeIcon])
        #expect(fetched.backend.iconFetches.count == 2)
    }

    /// Before its fetch ends a provider's button shows the name alone (`.fetching`); a fetch with no answer 5 s after it
    /// started counts as failed and leaves the name alone. The fetches are tracked tasks of the clock's activity, so the
    /// page is read as soon as the advance that passes the limit returns.
    @Test func pictureWithoutAnAnswerWithinFiveSecondsLeavesTheNameAlone() async throws {
        // Arrange
        let time = ManualTimeSource()
        let never = EventLatch()
        let harness = Self.sheet(time: time) { _ in
            _ = await never.wait()
            return .unavailable
        }
        harness.model.submitServer("example.org")
        await harness.model.awaitArrival({ await harness.backend.untilCalls(1) }, "the look-up")
        await time.settle()
        let waiting = Self.options(of: harness.model.state)
        let limits = time.continuous.sleepers.map { $0.deadline - time.continuous.now.offset }

        // Act
        await time.advance(by: .seconds(5) - .milliseconds(1))
        let beforeTheLimit = Self.options(of: harness.model.state)
        await time.advance(by: .milliseconds(1))

        // Assert
        let page = try #require(Self.options(of: harness.model.state))
        #expect(waiting?.picture(of: Self.gitlab) == .fetching)
        #expect(limits == [.seconds(5), .seconds(5)])
        #expect(beforeTheLimit?.picturesToFetch == [Self.forgeIcon, Self.gitlabIcon])
        #expect(page.picture(of: Self.gitlab) == .nameAlone)
        #expect(page.picturesToFetch.isEmpty)
        #expect(harness.model.runningTasks == 0)
    }

    /// The pictures are kept for the server while the sheet is open: going back and continuing fetches nothing again
    /// and shows the same pictures.
    @Test func picturesAreFetchedOncePerServerWhileTheSheetIsOpen() async throws {
        // Arrange
        let time = ManualTimeSource()
        let image = Self.picture()
        let harness = Self.sheet(time: time) { _ in .fetched(image) }
        harness.model.submitServer("example.org")
        await harness.model.settled()
        let first = harness.model.state

        // Act
        harness.model.chooseAnotherServer()
        harness.model.submitServer("example.org")
        await harness.model.settled()

        // Assert
        #expect(harness.model.state == first)
        #expect(Self.options(of: first)?.picture(of: Self.forge).image != nil)
        #expect(harness.backend.iconFetches.count == 2)
    }

    /// A fetch that gave no picture is not kept (audit once-and-order-2, G1-2): going back and continuing with the same
    /// server fetches that icon again, and a picture it now answers leads the button; a fetched picture is not
    /// fetched again.
    @Test func aPictureThatFailedIsFetchedAgainAtTheNextLookUp() async throws {
        // Arrange
        let time = ManualTimeSource()
        let image = Self.picture()
        let gitlabTries = Mutex(0)
        let harness = Self.sheet(time: time) { icon in
            guard icon == Self.gitlabIcon else {
                return .fetched(image)
            }
            let tries = gitlabTries.withLock { tries in
                tries += 1
                return tries
            }
            return tries == 1 ? .unavailable : .fetched(image)
        }
        harness.model.submitServer("example.org")
        await harness.model.settled()
        let failed = try #require(Self.options(of: harness.model.state))

        // Act
        harness.model.chooseAnotherServer()
        harness.model.submitServer("example.org")
        await harness.model.settled()

        // Assert
        let page = try #require(Self.options(of: harness.model.state))
        #expect(failed.picture(of: Self.gitlab) == .nameAlone)
        #expect(failed.picture(of: Self.forge).image != nil)
        #expect(page.picture(of: Self.gitlab).image != nil)
        #expect(page.picture(of: Self.forge).image != nil)
        #expect(harness.backend.iconFetches.sorted() == [Self.forgeIcon, Self.gitlabIcon, Self.gitlabIcon])
    }
}

/// A sign-in sheet and its scripted backend.
@MainActor
private struct PictureHarness {
    /// The sheet.
    let model: SignInModel
    /// The backend.
    let backend: ScriptedSignInBackend
}
