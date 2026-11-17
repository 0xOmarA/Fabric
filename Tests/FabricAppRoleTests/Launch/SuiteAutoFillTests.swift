import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A test copy opens no system AutoFill list beside its fields, and the shipping app keeps the system's
/// (`SuiteAutoFillChoice`, row K11 on 2026-11-17: "Auto-Complete 2 Results | 1Password… | Passwords…" beside a test
/// copy's password field, on the owner's screen). The choice follows the bundle's suite mark; `off` sets AppKit's two
/// AutoFill defaults false in the process's volatile argument domain, which is never written, and keeps the arguments
/// the process was started with; `system` touches nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SuiteAutoFillTests {
    /// The defaults' volatile argument domain now.
    static func arguments(of defaults: UserDefaults) -> [String: Any] {
        defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    }

    /// A bundle assembled for a test suite turns AutoFill off; a bundle without the suite mark, the shipping app, leaves
    /// it as the system has it.
    @Test func aTestCopyTurnsAutoFillOffAndTheShippingAppLeavesIt() throws {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "autofill"]

        // Act
        let copy = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let shipping = try AppLaunchOptions.read(bundle: Bundle(for: AutoFillBundleMarker.self), arguments: ["Fabric"], environment: environment)

        // Assert
        #expect(copy.autoFill == .off)
        #expect(shipping.autoFill == .system)
        #expect(AppLaunchOptions.production.autoFill == .system)
    }

    /// `off` sets both defaults false in the argument domain and keeps what the domain held (a launch argument);
    /// `system` leaves the domain exactly as it was.
    @Test func offSetsBothDefaultsInTheArgumentDomainAndSystemChangesNothing() throws {
        // Arrange
        let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: "autofill")))
        let before = Self.arguments(of: defaults)
        var withArgument = before
        withArgument["FabricAutoFillTestArgument"] = "kept"
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(withArgument, forName: UserDefaults.argumentDomain)
        defer {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(before, forName: UserDefaults.argumentDomain)
        }

        // Act
        SuiteAutoFillChoice.system.apply(to: defaults)
        let afterSystem = Self.arguments(of: defaults)
        SuiteAutoFillChoice.off.apply(to: defaults)
        let afterOff = Self.arguments(of: defaults)

        // Assert
        #expect(NSDictionary(dictionary: afterSystem).isEqual(to: withArgument))
        #expect(afterOff["FabricAutoFillTestArgument"] as? String == "kept")
        for key in SuiteAutoFillChoice.defaults {
            #expect(afterOff[key] as? Bool == false, "\(key)")
            #expect(defaults.object(forKey: key) as? Bool == false, "\(key) as AppKit reads it")
        }
    }

    /// The names of AppKit's text content types (`NSTextContentType`), so a scan of the sources tells a content type from
    /// another `content:` argument (an avatar's).
    static let appleContentTypes: Set<String> = [
        "username", "password", "newPassword", "oneTimeCode", "emailAddress", "telephoneNumber", "name", "namePrefix", "givenName",
        "middleName", "familyName", "nameSuffix", "nickname", "jobTitle", "organizationName", "location", "fullStreetAddress",
        "streetAddressLine1", "streetAddressLine2", "addressCity", "addressState", "addressCityAndState", "sublocality", "countryName",
        "postalCode", "URL", "creditCardNumber", "creditCardName", "creditCardExpiration", "creditCardSecurityCode", "creditCardType",
        "dateTime", "flightNumber", "shipmentTrackingNumber", "birthdate", "cellularEID", "cellularIMEI",
    ]

    /// The content types Fabric's fields declare, read from the sources, so a field of a new type cannot be missed: the
    /// right-hand sides of `contentType` and of a `content:` argument, and the cases of `SetupField.contentType`, that
    /// name one of AppKit's text content types.
    static func declaredContentTypes() throws -> Set<String> {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/FabricUI", directoryHint: .isDirectory)
        let pattern = try Regex(#"(?:contentType\s*=|content:)\s*\.([a-zA-Z]+)|:\s*\.(username|password|newPassword|oneTimeCode|emailAddress|telephoneNumber)\s*$"#)
            .anchorsMatchLineEndings()
        var found: Set<String> = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("contentType") || text.contains("NSTextContentType") || text.contains("content: .") else {
                continue
            }
            for match in text.matches(of: pattern) {
                if let name = (match.output[1].substring ?? match.output[2].substring).map(String.init), appleContentTypes.contains(name) {
                    found.insert(name)
                }
            }
        }
        return found
    }

    /// The text content types a field of Fabric can declare, by the name its source uses.
    static let contentTypes: [String: NSTextContentType] = [
        "username": .username, "password": .password, "newPassword": .newPassword, "oneTimeCode": .oneTimeCode,
        "emailAddress": .emailAddress, "telephoneNumber": .telephoneNumber,
    ]

    /// In a process a test copy's choice applies to, a field of every content type Fabric's fields declare (secure for
    /// the password types), focused, has no child window and no "Auto-Complete", "1Password" or "Passwords" element in
    /// its window's tree, and AppKit reads every AutoFill default false. The content types are read from the sources: one
    /// this test does not know fails it. The window never shows and no run-loop pass runs, so the list, which AppKit
    /// offers a moment after a field takes focus, could not open here anyway: what this test holds the copy to is the
    /// defaults AppKit reads for every field.
    @Test func aFocusedFieldOfEveryDeclaredContentTypeOpensNoAutoFillList() throws {
        // Arrange
        _ = NSApplication.shared
        SuiteAutoFillChoice.off.apply(to: .standard)
        let declared = try Self.declaredContentTypes()
        let unknown = declared.subtracting(Self.contentTypes.keys)
        let window = NSWindow(
            contentRect: CGRect(x: -20000, y: -20000, width: 400, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false

        // Act
        var opened: [String: [String]] = [:]
        for name in declared.sorted() {
            guard let contentType = Self.contentTypes[name] else {
                continue
            }
            let field = ["password", "newPassword"].contains(name) ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
            field.frame = CGRect(x: 20, y: 40, width: 300, height: 24)
            field.contentType = contentType
            window.contentView?.addSubview(field)
            let focused = window.makeFirstResponder(field)
            let listed = Self.names(in: window).filter { $0.contains("Auto-Complete") || $0.contains("1Password") || $0.contains("Passwords") }
            opened[name] = (focused ? [] : ["not focused"]) + (window.childWindows ?? []).map { "\(type(of: $0))" } + listed
            field.removeFromSuperview()
        }
        window.close()

        // Assert
        #expect(declared.isSuperset(of: ["username", "password", "newPassword", "oneTimeCode"]), "\(declared)")
        #expect(unknown.isEmpty, "a field declares a content type this test does not cover: \(unknown)")
        let anyOpened = opened.filter { !$0.value.isEmpty }
        #expect(anyOpened.isEmpty, "\(anyOpened)")
        for key in SuiteAutoFillChoice.defaults {
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == false, "\(key)")
        }
    }

    /// Every label, title and value in `window`'s accessibility tree, as an assistive tool reads it.
    static func names(in window: NSWindow) -> [String] {
        var names: [String] = []
        var pending: [Any] = [window]
        while let element = pending.popLast() {
            if let window = element as? NSWindow {
                names += [window.accessibilityLabel(), window.accessibilityTitle(), window.accessibilityValue() as? String].compactMap(\.self)
                pending += (window.accessibilityChildren() ?? []) + (window.childWindows ?? [])
            } else if let view = element as? NSView {
                names += [view.accessibilityLabel(), view.accessibilityTitle(), view.accessibilityValue() as? String].compactMap(\.self)
                pending += view.accessibilityChildren() ?? []
            } else if let part = element as? NSAccessibilityElement {
                names += [part.accessibilityLabel(), part.accessibilityTitle(), part.accessibilityValue() as? String].compactMap(\.self)
                pending += part.accessibilityChildren() ?? []
            }
        }
        return names
    }
}

/// A class of this test bundle, whose bundle carries no suite mark.
private final class AutoFillBundleMarker {}
