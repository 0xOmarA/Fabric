import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The region a number typed on the composed app's password page is dialled from (DESIGN 3.22.5 "Account field",
/// `user_identifier.yaml`): the region pop-up starts at the Mac's region, which the app injects as its
/// `InterfaceParts.locale` through `SignInSurface` into `SignInComposition`, so the country `m.id.phone` carries follows
/// the injected locale and never the test process's own. A locale that names no country leaves the pop-up empty, and a
/// number is not sent until the user picks one.
///
/// Weaker oracle for the server: the wire answers discovery and refuses `POST /login` as a homeserver would (the scene
/// has no network); what is checked is the identifier the production composition put on the wire.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PhoneRegionCompositionTests {
    /// A national number, as a user in any country might type it.
    static let nationalNumber = "030 1234567"

    /// Launches the composed app of a new scene on a Mac whose locale is `locale`, looks up the scripted server on the
    /// window's sign-in page, types the national number with a password, and returns what the page and the wire then
    /// show; the app quits afterwards.
    private static func typeNationalNumber(onAMacIn locale: Locale) async throws -> TypedNumber {
        let scene = try AppScene()
        SignInCompositionTests.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        scene.transport.answer(.post, login, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Invalid credentials"}"#)
        let composition = Self.composition(of: scene, locale: locale)
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let selected = signIn.model.phoneRegion
        signIn.model.signIn(user: nationalNumber, password: "secret")
        await scene.settle { !SignInCompositionTests.isWorking(signIn.model.state) }
        let state = signIn.model.state
        let countries = try scene.transport.requests(.post, login).map { request in
            try JSONDocument.parse(request.body).root.member("identifier").decode(String.self, at: "country")
        }
        _ = await scene.quit(composition, run: run)
        return TypedNumber(selected: selected, countries: countries, state: state)
    }

    /// The scene's composition with every part as the scene builds it except the locale, which is `locale`.
    private static func composition(of scene: AppScene, locale: Locale) -> AppComposition {
        let parts = scene.parts
        let localized = InterfaceParts(
            frames: parts.frames, presentation: parts.presentation, exporter: parts.exporter, chooser: parts.chooser,
            activator: parts.activator, recording: parts.recording, time: parts.time, clock: parts.clock, locale: locale,
            webSessions: parts.webSessions, prompts: parts.prompts, preferences: parts.preferences, calls: parts.calls,
            systemSettings: parts.systemSettings, timeZone: parts.timeZone, sounds: parts.sounds, capture: parts.capture, links: parts.links)
        return AppComposition(parts: localized, interval: Signposts.begin(.launchFirstFrame), signIn: .none)
    }

    /// The path of the sign-in endpoint.
    static let login = "/_matrix/client/v3/login"

    /// The same national number typed on a Mac in Germany and on one in the United Kingdom goes out as `m.id.phone`
    /// with country "DE" and "GB": the pop-up of each composed window starts at the region of the locale the app was
    /// given.
    @Test func nationalNumberGoesOutWithTheRegionOfTheInjectedLocale() async throws {
        // Arrange
        let germany = Locale(identifier: "de_DE")
        let unitedKingdom = Locale(identifier: "en_GB")

        // Act
        let german = try await Self.typeNationalNumber(onAMacIn: germany)
        let british = try await Self.typeNationalNumber(onAMacIn: unitedKingdom)

        // Assert
        #expect(german.selected == PhoneRegion(code: "DE"))
        #expect(british.selected == PhoneRegion(code: "GB"))
        #expect(german.countries == ["DE"])
        #expect(british.countries == ["GB"])
    }

    /// On a Mac whose locale names the world rather than a country (`en_001`), the pop-up starts empty: the number is
    /// not sent and the page asks for the country it is dialled from.
    @Test func numberOnAMacWhoseLocaleNamesNoCountryAsksForTheCountry() async throws {
        // Arrange
        let world = Locale(identifier: "en_001")

        // Act
        let typed = try await Self.typeNationalNumber(onAMacIn: world)

        // Assert
        #expect(typed.selected == nil)
        #expect(typed.countries.isEmpty)
        guard case .choosing(_, .phoneRegionNeeded) = typed.state else {
            Issue.record("the page did not ask for the country: \(typed.state)")
            return
        }
    }
}

/// What the composed sign-in page and the wire showed after a national number was typed.
@MainActor
private struct TypedNumber {
    /// The region pop-up's selection when the methods were shown.
    let selected: PhoneRegion?
    /// The `country` of each `POST /login` identifier, in order.
    let countries: [String]
    /// The page's state once the attempt ended.
    let state: SignInState
}
