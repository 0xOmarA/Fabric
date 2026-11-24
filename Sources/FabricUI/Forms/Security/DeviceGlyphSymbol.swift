internal import FabricPresentation

/// Device symbols shared by verification and Settings.
extension DeviceGlyph {
    /// The design symbol for this device kind in the verification sheet, requests, and Settings list (3.14.1).
    var symbolName: SymbolName {
        switch self {
        case .laptop: .laptopcomputer
        case .desktop: .desktopcomputer
        case .phone: .iphone
        }
    }
}
