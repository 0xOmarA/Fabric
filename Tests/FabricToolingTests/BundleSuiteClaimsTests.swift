import FabricTestScratchTesting
import Foundation
import Testing

/// A test copy claims no URL scheme, no document type and no Service (`scripts/bundle-app.sh`'s `app_strip_suite_claims` and
/// `app_check_suite_claims`, which `bundle.sh` runs for every `--suite` bundle and in every verification): LaunchServices
/// then never chooses one for a `matrix:` link, a sign-in callback or a file, and never lists its "Open in" Service in
/// the owner's Services menu, so nothing but a test starts it. The real app keeps its two schemes and its Service. The tests run the script's own functions on an `Info.plist` rendered from the checked-in
/// template and `Identity.plist` by `app_render_info_plist`.
@Suite(.scratchDirectory)
struct BundleSuiteClaimsTests {
    /// What one run of the functions did: its status, its standard error and the rendered `Info.plist`.
    struct Rendered {
        /// The script's exit status.
        let status: Int32
        /// Its standard error.
        let standardError: String
        /// The `Info.plist` it left.
        let info: RenderedInfo
    }

    /// The keys of a rendered `Info.plist` these tests read.
    struct RenderedInfo: Decodable {
        /// One URL type.
        struct URLType: Decodable {
            /// Its schemes.
            let CFBundleURLSchemes: [String]?
        }

        /// One entry of a list whose contents these tests do not read.
        struct AnyEntry: Decodable {
            /// Reads nothing.
            init(from decoder: any Decoder) throws {}
        }

        /// One Service.
        struct Service: Decodable {
            /// Its menu item's titles.
            let NSMenuItem: [String: String]?
            /// The method it calls.
            let NSMessage: String?
            /// The port it is sent to.
            let NSPortName: String?
            /// The types it takes.
            let NSSendTypes: [String]?
        }

        /// The URL types.
        let CFBundleURLTypes: [URLType]?
        /// The Services.
        let NSServices: [Service]?
        /// The document types.
        let CFBundleDocumentTypes: [AnyEntry]?
        /// The suite mark.
        let FabricTestSuite: String?
        /// Whether the bundle checks in as an accessory application.
        let LSUIElement: Bool?
    }

    /// Renders the development bundle's `Info.plist` into a scratch app, marks it as a test copy when `suite` is set,
    /// runs the strip step when `strip`, the accessory mark when `mark`, then the check.
    static func render(suite: String?, strip: Bool, mark: Bool = false) async throws -> Rendered {
        let app = try Tooling.makeScratchDirectory().appending(path: "Fabric.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        let plist = app.appending(path: "Contents/Info.plist").path(percentEncoded: false)
        let lines = [
            "set -uo pipefail",
            "REPO_ROOT='\(Tooling.repositoryRoot.path(percentEncoded: false))'",
            "IDENTITY_PLIST=\"$REPO_ROOT/Packaging/Identity.plist\"",
            "IDENTITY_KEY=development",
            "source \"$REPO_ROOT/scripts/bundle-app.sh\"",
            "app_render_info_plist \"$1\" || exit 2",
            suite.map { "plutil -replace FabricTestSuite -string \($0) \"$1/Contents/Info.plist\" || exit 3" } ?? ":",
            strip ? "app_strip_suite_claims \"$1\" || exit 4" : ":",
            mark ? "app_mark_suite_accessory \"$1\" || exit 6" : ":",
            "app_check_suite_claims \"$1\" || exit 5",
        ]
        let result = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: ["-c", lines.joined(separator: "\n"), "bash", app.path(percentEncoded: false)])
        let data = try Data(contentsOf: URL(filePath: plist))
        return Rendered(status: result.status, standardError: result.standardError, info: try PropertyListDecoder().decode(RenderedInfo.self, from: data))
    }

    /// A test copy's `Info.plist` after the strip step holds no URL type at all, the sign-in callback's included, and no
    /// Service, and passes the check.
    @Test func copyClaimsNoSchemeAfterTheStrip() async throws {
        // Arrange
        let suite = "gui"

        // Act
        let rendered = try await Self.render(suite: suite, strip: true)

        // Assert
        #expect(rendered.status == 0, "\(rendered.standardError)")
        #expect(rendered.info.CFBundleURLTypes == nil)
        #expect(rendered.info.CFBundleDocumentTypes == nil)
        #expect(rendered.info.NSServices == nil)
        #expect(rendered.info.FabricTestSuite == suite)
    }

    /// A test copy that still carries the template's URL types is refused by the check, which names the key.
    @Test func copyStillClaimingSchemesIsRefused() async throws {
        // Arrange
        let suite = "gui"

        // Act
        let rendered = try await Self.render(suite: suite, strip: false)

        // Assert
        #expect(rendered.status == 5)
        #expect(rendered.standardError.contains("carries CFBundleURLTypes"))
    }

    /// The real app keeps both schemes, `matrix` and its identifier for the sign-in callback, and the check leaves it be.
    @Test func realAppKeepsItsTwoSchemes() async throws {
        // Arrange
        let suite: String? = nil

        // Act
        let rendered = try await Self.render(suite: suite, strip: false)
        let schemes = (rendered.info.CFBundleURLTypes ?? []).flatMap { $0.CFBundleURLSchemes ?? [] }

        // Assert
        #expect(rendered.status == 0, "\(rendered.standardError)")
        #expect(schemes.sorted() == ["app.fabric.mac.dev", "matrix"])
    }

    /// A test copy that carries the template's Service but no URL type is refused by the check, which names the key: a
    /// copy that listed "Open in" in the owner's Services menu could be started by it.
    @Test func copyStillOfferingTheServiceIsRefused() async throws {
        // Arrange
        let app = try Tooling.makeScratchDirectory().appending(path: "Fabric.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        let lines = [
            "set -uo pipefail",
            "REPO_ROOT='\(Tooling.repositoryRoot.path(percentEncoded: false))'",
            "IDENTITY_PLIST=\"$REPO_ROOT/Packaging/Identity.plist\"",
            "IDENTITY_KEY=development",
            "source \"$REPO_ROOT/scripts/bundle-app.sh\"",
            "app_render_info_plist \"$1\" || exit 2",
            "plutil -replace FabricTestSuite -string gui \"$1/Contents/Info.plist\" || exit 3",
            "plutil -remove CFBundleURLTypes \"$1/Contents/Info.plist\" || exit 4",
            "app_check_suite_claims \"$1\" || exit 5",
        ]

        // Act
        let result = try await Tooling.run(URL(filePath: "/bin/bash"), arguments: ["-c", lines.joined(separator: "\n"), "bash", app.path(percentEncoded: false)])

        // Assert
        #expect(result.status == 5)
        #expect(result.standardError.contains("carries NSServices"))
    }

    /// The real app offers one Service, "Open in" and its display name, taking plain text and URLs, sent to its own port
    /// as `openLinkService`, the method its Service provider answers; no template placeholder is left in it.
    @Test func realAppOffersOpenInItsNameAsAService() async throws {
        // Arrange
        let suite: String? = nil

        // Act
        let rendered = try await Self.render(suite: suite, strip: false)
        let services = rendered.info.NSServices ?? []

        // Assert
        #expect(rendered.status == 0, "\(rendered.standardError)")
        #expect(services.count == 1)
        #expect(services.first?.NSMessage == "openLinkService")
        #expect(services.first?.NSMenuItem?["default"]?.hasPrefix("Open in Fabric") == true)
        #expect(services.first?.NSPortName?.hasPrefix("Fabric") == true)
        #expect(services.first?.NSSendTypes == ["public.utf8-plain-text", "public.url"])
    }

    /// A gui test copy declares LSUIElement, so macOS never brings it forward when it is launched beside another test
    /// copy that holds the front (row D12, 2026-11-23); `bundle.sh` marks only `--suite gui`.
    @Test func guiCopyChecksInAsAnAccessoryApplication() async throws {
        // Arrange
        let suite = "gui"

        // Act
        let rendered = try await Self.render(suite: suite, strip: true, mark: true)

        // Assert
        #expect(rendered.status == 0, "\(rendered.standardError)")
        #expect(rendered.info.LSUIElement == true)
    }

    /// The real app's Info.plist carries no LSUIElement: it is a regular application from its check-in.
    @Test func realAppIsNoAccessoryApplication() async throws {
        // Arrange
        let suite: String? = nil

        // Act
        let rendered = try await Self.render(suite: suite, strip: false)

        // Assert
        #expect(rendered.status == 0, "\(rendered.standardError)")
        #expect(rendered.info.LSUIElement == nil)
    }

    /// `bundle.sh` runs the accessory mark in its branch for `--suite gui` and nowhere else.
    @Test func bundleScriptMarksOnlyWindowSuiteCopies() throws {
        // Arrange
        let script = try String(contentsOf: Tooling.repositoryRoot.appending(path: "scripts/bundle.sh"), encoding: .utf8)
        let opening = "if [[ \"$SUITE\" == gui ]]; then"

        // Act
        let calls = script.components(separatedBy: "\n").filter { $0.contains("app_mark_suite_accessory \"") }
        let branch = script.components(separatedBy: opening).dropFirst().first?.components(separatedBy: "\nfi").first ?? ""

        // Assert
        #expect(calls.count == 1)
        #expect(branch.contains("app_mark_suite_accessory \"$APP\""))
    }
}
