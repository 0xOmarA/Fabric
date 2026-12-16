package import AppKit
package import FabricTextLayout

/// How a symbol is drawn (DESIGN.md 2.8's rendering rules).
nonisolated package enum SymbolRendering: Sendable, Hashable, CaseIterable {
    /// Template monochrome in the colour of the text beside it: everywhere unless a row says otherwise.
    case template
    /// Hierarchical: devices and contact addresses only.
    case hierarchical
    /// Multicolour: only the tier-2 warning triangle.
    case multicolour
}

/// One use of a symbol: its name, size, weight and rendering, as 2.8's table and the components give them.
nonisolated package struct SymbolUse: Sendable, Hashable {
    /// The symbol.
    package let name: SymbolName
    /// The point size.
    package let pointSize: CGFloat
    /// The weight, matched to the text beside it.
    package let weight: LatoWeight
    /// The rendering.
    package let rendering: SymbolRendering

    /// A use; template unless stated.
    package init(_ name: SymbolName, _ pointSize: CGFloat, _ weight: LatoWeight = .regular, rendering: SymbolRendering = .template) {
        self.name = name
        self.pointSize = pointSize
        self.weight = weight
        self.rendering = rendering
    }
}

/// The symbols of DESIGN.md 2.8 as images: SF Symbols from the system, configured at the size and weight given and
/// the medium scale, and the four custom symbols from `Design/Symbols.xcassets` through
/// `NSImage(symbolName:bundle:variableValue:)` (A.6), found by `SymbolCatalogue`.
///
/// ```swift
/// let warning = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 20, rendering: .hierarchical))
/// let react = FabricSymbol.image(SymbolUse(.fabricFaceSmilingBadgePlus, 15))
/// ```
nonisolated package enum FabricSymbol {
    /// One configured vector image serves many controls. Each control receives a copy so a tab can
    /// change its accessibility description without changing the same symbol in a menu or toolbar.
    @MainActor private static let configuredImages: NSCache<CacheKey, NSImage> = {
        let images = NSCache<CacheKey, NSImage>()
        images.countLimit = 384
        return images
    }()

    private final class CacheKey: NSObject {
        let use: SymbolUse

        init(_ use: SymbolUse) { self.use = use }

        override var hash: Int { use.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? CacheKey)?.use == use }
    }

    /// The image of `use`, configured; nil only when the symbol does not exist on this Mac, which `SymbolAudit` and
    /// the token test rule out for every name in the table, or when a custom symbol's catalogue is in no place
    /// `SymbolCatalogue` looks, which `productionBundleCarriesTheCustomSymbolsAndTheAccent` rules out for the app.
    @MainActor
    package static func image(_ use: SymbolUse) -> NSImage? {
        let key = CacheKey(use)
        if let image = configuredImages.object(forKey: key)?.copy() as? NSImage { return image }
        let base: NSImage?
        if use.name.isCustom {
            base = SymbolCatalogue.bundle.flatMap { NSImage(symbolName: use.name.rawValue, bundle: $0, variableValue: 1) }
        } else {
            base = NSImage(systemSymbolName: use.name.rawValue, accessibilityDescription: nil)
        }
        guard let base else {
            return nil
        }
        var configuration = Self.configuration(of: use)
        switch use.rendering {
        case .template: break
        case .hierarchical: configuration = configuration.applying(.preferringHierarchical())
        case .multicolour: configuration = configuration.applying(.preferringMulticolor())
        }
        let configured = base.withSymbolConfiguration(configuration) ?? base
        configured.isTemplate = use.rendering == .template
        if let copy = configured.copy() as? NSImage { configuredImages.setObject(copy, forKey: key) }
        return configured
    }

    /// The size, weight and scale `use` asks for.
    private static func configuration(of use: SymbolUse) -> NSImage.SymbolConfiguration {
        NSImage.SymbolConfiguration(pointSize: use.pointSize, weight: use.weight.appKit, scale: .medium)
    }

    /// The image of a hierarchical `use` in `colour`: hierarchical symbols take their colour in the configuration, not
    /// from a tint (devices and contact addresses, 2.8). The colour joins `use`'s size and weight: a configuration of
    /// the colour alone would replace them, drawing the symbol at the system's 13 pt.
    @MainActor
    package static func image(_ use: SymbolUse, hierarchicalColour colour: NSColor) -> NSImage? {
        image(use)?.withSymbolConfiguration(configuration(of: use).applying(NSImage.SymbolConfiguration(hierarchicalColor: colour)))
    }
}

/// Where the custom symbols of `Design/Symbols.xcassets` load from (DESIGN.md 2.8, A.6; BB 1.4; CR-W14-55).
///
/// `scripts/bundle.sh` compiles the catalogue into the app's own `Contents/Resources/Assets.car` beside the icon and
/// the accent colour, so in `build/Fabric.app` the main bundle holds the symbols. `swift run`, the test runners and the
/// renders run from the build products folder, where SwiftPM puts the processed catalogue into FabricUI's resource
/// bundle, `Fabric_FabricUI.bundle`. SwiftPM's generated `Bundle.module` would trap when that bundle is missing, as it
/// is in the assembled app, so FabricUI never reads it: this lookup answers nil instead, and the symbol draws nothing.
///
/// ```swift
/// let bundle = SymbolCatalogue.locate(main: .main, module: Bundle(for: SymbolCatalogue.Marker.self))
/// ```
nonisolated package enum SymbolCatalogue {
    /// The name of FabricUI's SwiftPM resource bundle (package `Fabric`, target `FabricUI`).
    package static let resourceBundleName = "Fabric_FabricUI.bundle"

    /// The custom symbol that marks a bundle as holding the catalogue.
    package static let marker = SymbolName.fabricFaceSmiling

    /// The bundle holding the custom symbols in this process, looked up once.
    package static let bundle: Bundle? = locate(main: .main, module: Bundle(for: Marker.self))

    /// The first bundle that draws `marker`: `main` itself (the assembled app), else FabricUI's resource bundle in
    /// `main`'s resources, beside `main` (a command-line tool or test runner in the build products folder), in
    /// `module`'s resources or beside `module` (the test bundle FabricUI is linked into); nil when none does.
    package static func locate(main: Bundle, module: Bundle) -> Bundle? {
        if holdsCatalogue(main) {
            return main
        }
        let folders = [main.resourceURL, main.bundleURL, module.resourceURL, module.bundleURL.deletingLastPathComponent()]
        return folders.lazy.compactMap { $0 }.compactMap { Bundle(url: $0.appending(path: resourceBundleName)) }.first(where: holdsCatalogue)
    }

    /// Whether `bundle`'s asset catalogue has the custom symbols.
    package static func holdsCatalogue(_ bundle: Bundle) -> Bool {
        NSImage(symbolName: marker.rawValue, bundle: bundle, variableValue: 1) != nil
    }

    /// A class of FabricUI, whose bundle is the image FabricUI is linked into.
    package final class Marker {}
}
