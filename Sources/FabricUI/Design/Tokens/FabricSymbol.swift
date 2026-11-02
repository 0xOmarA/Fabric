package import AppKit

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
    package let weight: FontWeight
    /// The rendering.
    package let rendering: SymbolRendering

    /// A use; template unless stated.
    package init(_ name: SymbolName, _ pointSize: CGFloat, _ weight: FontWeight = .regular, rendering: SymbolRendering = .template) {
        self.name = name
        self.pointSize = pointSize
        self.weight = weight
        self.rendering = rendering
    }
}

/// The symbols of DESIGN.md 2.8 as images: SF Symbols from the system, configured at the size and weight given and
/// the medium scale, and the three custom symbols from `Design/Symbols.xcassets` through
/// `NSImage(symbolName:bundle:variableValue:)` (A.6).
///
/// ```swift
/// let warning = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 20, rendering: .hierarchical))
/// let react = FabricSymbol.image(SymbolUse(.fabricFaceSmilingBadgePlus, 15))
/// ```
nonisolated package enum FabricSymbol {
    /// The image of `use`, configured; nil only when the symbol does not exist on this Mac, which `SymbolAudit` and
    /// the token test rule out for every name in the table.
    @MainActor
    package static func image(_ use: SymbolUse) -> NSImage? {
        let base: NSImage?
        if use.name.isCustom {
            base = NSImage(symbolName: use.name.rawValue, bundle: symbolBundle, variableValue: 1)
        } else {
            base = NSImage(systemSymbolName: use.name.rawValue, accessibilityDescription: nil)
        }
        guard let base else {
            return nil
        }
        var configuration = NSImage.SymbolConfiguration(pointSize: use.pointSize, weight: use.weight.appKit, scale: .medium)
        switch use.rendering {
        case .template: break
        case .hierarchical: configuration = configuration.applying(.preferringHierarchical())
        case .multicolour: configuration = configuration.applying(.preferringMulticolor())
        }
        let configured = base.withSymbolConfiguration(configuration) ?? base
        configured.isTemplate = use.rendering == .template
        return configured
    }

    /// The image of a hierarchical `use` in `colour`: hierarchical symbols take their colour in the configuration, not
    /// from a tint (devices and contact addresses, 2.8).
    @MainActor
    package static func image(_ use: SymbolUse, hierarchicalColour colour: NSColor) -> NSImage? {
        image(use)?.withSymbolConfiguration(NSImage.SymbolConfiguration(hierarchicalColor: colour))
    }

    /// The bundle that holds `Symbols.xcassets`, FabricUI's resource bundle.
    package static var symbolBundle: Bundle {
        Bundle.module
    }
}
