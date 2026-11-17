import AppKit
import FabricAppRole
import Foundation
import Testing

/// A test copy opens no system AutoFill list beside its fields, and the shipping app keeps the system's
/// (`SuiteAutoFillChoice`, row K11 on 2026-11-17: "Auto-Complete 2 Results | 1Password… | Passwords…" beside a test
/// copy's password field, on the owner's screen). The choice follows the bundle's suite mark; `off` sets AppKit's two
/// AutoFill defaults false in the process's volatile argument domain, which is never written, and keeps the arguments
/// the process was started with; `system` touches nothing.
@MainActor
@Suite(.serialized)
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
        let defaults = try #require(UserDefaults(suiteName: "fabric-autofill-\(UUID().uuidString)"))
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

    /// In a process a test copy's choice applies to, a secure field focused in a key window has no child window and no
    /// "Auto-Complete" element in its window's tree, and AppKit reads both defaults false. The window lies far from every
    /// display, so nothing of it, or of a list, can show.
    @Test func aFocusedSecureFieldOpensNoAutoFillList() throws {
        // Arrange
        _ = NSApplication.shared
        SuiteAutoFillChoice.off.apply(to: .standard)
        let window = NSWindow(
            contentRect: CGRect(x: -20000, y: -20000, width: 400, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let field = NSSecureTextField(frame: CGRect(x: 20, y: 40, width: 300, height: 24))
        window.contentView?.addSubview(field)

        // Act
        window.makeKeyAndOrderFront(nil)
        let focused = window.makeFirstResponder(field)
        for _ in 0..<50 {
            _ = RunLoop.main.run(mode: .default, before: .distantPast)
        }
        let children = window.childWindows ?? []
        let names = Self.names(in: window)
        window.orderOut(nil)
        window.close()

        // Assert
        #expect(focused)
        #expect(children.isEmpty, "\(children)")
        #expect(!names.contains { $0.contains("Auto-Complete") }, "\(names)")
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
