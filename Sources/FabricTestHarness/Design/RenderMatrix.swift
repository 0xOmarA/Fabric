package import FabricJSON
package import Foundation

/// The appearance a render is drawn in. Each render sets it explicitly, so the Mac's own appearance never leaks
/// into a render (DESIGN.md 5.4 step 4).
package enum DesignAppearance: String, Sendable, CaseIterable {
    /// Dark Aqua, judged against Slack's dark Aubergine captures and the owner's anchors (DESIGN.md 5.6).
    case dark
    /// Aqua, judged against Slack's light Aubergine captures (DESIGN.md 5.6).
    case light
}

/// Whether a render uses the high-contrast variant of its appearance (set C: the accessibility high-contrast Aqua
/// appearances plus `DisplayOptions.increaseContrast`, DESIGN.md 5.3).
package enum DesignContrast: String, Sendable, CaseIterable {
    /// The standard appearance.
    case standard
    /// `accessibilityHighContrastDarkAqua` or `accessibilityHighContrastAqua`, with Increase Contrast set.
    case high
}

/// The sets of the render matrix (DESIGN.md 5.3, revision 3); a render names the set that asked for it, so the
/// critic packet can group a surface's renders the way the rubric reads them.
package enum RenderSet: String, Sendable, CaseIterable {
    /// Every row of every state table of section 3, light and dark, at 1440 x 900.
    case a = "A"
    /// Window sizes: 760 x 480, either side of the gutter threshold and of the list collapse, 1440 x 900, 1680 x 1050.
    case b = "B"
    /// Increase Contrast: every render of set A in light IC and dark IC.
    case c = "C"
    /// Reduce Transparency (variant `rt`).
    case d = "D"
    /// Text steps 1, 6 and 7 (variants `t1`, `t6`, `t7`).
    case e = "E"
    /// List sizes small, medium and large, and the list pane at 200 and 199 pt.
    case f = "F"
    /// Locales: `ar` and `de_DE` (W13.2).
    case g = "G"
    /// Scale: row 20's large account.
    case h = "H"
    /// The inactive window (variant `inactive`).
    case i = "I"
    /// Reduce Transparency and Increase Contrast together (variant `rt-ic`).
    case j = "J"
    /// Differentiate Without Color (variant `dwc`).
    case k = "K"
    /// Slack pairs: each capture beside the same state from the corpus, in the capture's mode.
    case r = "R"
    /// Approved-render pairs: the 16 states of DIR §2.
    case v = "V"

    /// The appearances the set renders in; set R takes each capture's own mode and set G renders light only.
    package var appearances: [DesignAppearance] {
        switch self {
        case .a, .b, .c, .d, .e, .f, .h, .i, .j, .k, .r, .v: [.light, .dark]
        case .g: [.light]
        }
    }

    /// The contrast variant the set renders in.
    package var contrast: DesignContrast {
        switch self {
        case .c, .j: .high
        case .a, .b, .d, .e, .f, .g, .h, .i, .k, .r, .v: .standard
        }
    }

    /// The window sizes the set renders at; set R uses each capture's own size when it shows a whole window.
    package var sizes: [DesignSize] {
        switch self {
        case .b: DesignSize.setB
        case .a, .c, .d, .e, .f, .g, .h, .i, .j, .k, .v: [.standard]
        case .r: [.capture]
        }
    }

    /// The variant token the set's renders carry in their file names, or `nil` for sets that need none.
    package var variant: String? {
        switch self {
        case .d: "rt"
        case .i: "inactive"
        case .j: "rt-ic"
        case .k: "dwc"
        case .a, .b, .c, .e, .f, .g, .h, .r, .v: nil
        }
    }
}

/// The four accessibility display flags a render injects (`DisplayOptions` of DESIGN.md 2.1); Fabric's own drawing
/// reads them, system controls follow the real setting.
package struct DesignDisplayOptions: Sendable, Hashable {
    /// Reduce Transparency.
    package let reduceTransparency: DisplayFlag
    /// Increase Contrast.
    package let increaseContrast: DisplayFlag
    /// Reduce Motion.
    package let reduceMotion: DisplayFlag
    /// Differentiate Without Colour.
    package let differentiateWithoutColour: DisplayFlag

    /// Options from their four flags.
    package init(reduceTransparency: DisplayFlag, increaseContrast: DisplayFlag, reduceMotion: DisplayFlag, differentiateWithoutColour: DisplayFlag) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
        self.differentiateWithoutColour = differentiateWithoutColour
    }

    /// Every flag off: the default of sets A, B, E to H and R.
    package static let standard = DesignDisplayOptions(reduceTransparency: .off, increaseContrast: .off, reduceMotion: .off, differentiateWithoutColour: .off)
}

/// One accessibility display flag.
package enum DisplayFlag: String, Sendable, Hashable {
    /// The flag is set.
    case on
    /// The flag is not set.
    case off
}

/// Which render a file holds: its surface and state, appearance, contrast, window size and optional variant, which
/// together give its path `<surface>/<state>.<appearance>.<contrast>.<size>[.<variant>].png` (DESIGN.md 5.4 step 5).
package struct RenderKey: Sendable, Hashable {
    /// The surface, as DESIGN.md names it in lower case (`s3`, `s8`, `c24`, `gallery`).
    package let surface: String
    /// The state of the surface's table (`no-selection`, `design-review`).
    package let state: String
    /// The appearance.
    package let appearance: DesignAppearance
    /// The contrast variant.
    package let contrast: DesignContrast
    /// The window size.
    package let size: DesignSize
    /// A further distinction (`s20`, `reduce-transparency`, `day-3`), or `nil`.
    package let variant: String?

    /// A key from its parts; each name must be a token of lower-case letters, digits and hyphens, so every key is one
    /// file name and two keys never share a path.
    package init(
        surface: String, state: String, appearance: DesignAppearance, contrast: DesignContrast = .standard, size: DesignSize = .standard,
        variant: String? = nil
    ) throws(RenderKeyError) {
        try Self.check(surface, as: .surface)
        try Self.check(state, as: .state)
        if let variant {
            try Self.check(variant, as: .variant)
        }
        self.surface = surface
        self.state = state
        self.appearance = appearance
        self.contrast = contrast
        self.size = size
        self.variant = variant
    }

    /// The file name of the render's PNG.
    package var fileName: String {
        [state, appearance.rawValue, contrast.rawValue, size.token, variant].compactMap(\.self).joined(separator: ".") + ".png"
    }

    /// The file name of the render's sidecar, next to the PNG.
    package var sidecarName: String {
        [state, appearance.rawValue, contrast.rawValue, size.token, variant].compactMap(\.self).joined(separator: ".") + ".json"
    }

    /// The PNG's path inside a run folder.
    package func pngURL(in run: URL) -> URL {
        run.appending(path: surface, directoryHint: .isDirectory).appending(path: fileName, directoryHint: .notDirectory)
    }

    /// The sidecar's path inside a run folder.
    package func sidecarURL(in run: URL) -> URL {
        run.appending(path: surface, directoryHint: .isDirectory).appending(path: sidecarName, directoryHint: .notDirectory)
    }

    /// Fails unless `text` is a non-empty token of `a` to `z`, `0` to `9` and `-`.
    private static func check(_ text: String, as part: RenderKeyPart) throws(RenderKeyError) {
        let allowed = text.utf8.allSatisfy { byte in
            (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || byte == UInt8(ascii: "-")
        }
        guard !text.isEmpty, allowed else {
            throw .notAToken(part: part, text: text)
        }
    }
}

/// The part of a render key that was refused.
package enum RenderKeyPart: String, Sendable, Equatable {
    /// The surface name.
    case surface
    /// The state name.
    case state
    /// The variant name.
    case variant
}

/// Why a render key could not be made.
package enum RenderKeyError: Error, Sendable, Equatable {
    /// A part is empty or holds something other than lower-case letters, digits and hyphens.
    case notAToken(part: RenderKeyPart, text: String)
}

/// Where a run's renders go: `.build/design-renders/<run>/` of the repository (DESIGN.md 5.4 step 5), or the
/// folder `FABRIC_DESIGN_RENDERS` names (`scripts/design-renders.sh` sets it), so renders never leave the repository.
package struct RenderRunFolder: Sendable, Equatable {
    /// The run folder.
    package let url: URL

    /// A folder from its location.
    package init(url: URL) {
        self.url = url
    }

    /// The folder of a new run named `run` under `root`, the repository's `.build/design-renders`.
    package static func new(named run: String, under root: URL) -> RenderRunFolder {
        RenderRunFolder(url: root.appending(path: run, directoryHint: .isDirectory))
    }
}

/// Render keys in JSON, as sidecars and packets name their render.
extension RenderKey: JSONCodable {
    /// Reads a key.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            try self.init(
                surface: try json.decode(String.self, at: "surface"), state: try json.decode(String.self, at: "state"),
                appearance: try DesignJSON.enumeration(DesignAppearance.self, at: "appearance", of: json),
                contrast: try DesignJSON.enumeration(DesignContrast.self, at: "contrast", of: json), size: try json.decode(DesignSize.self, at: "size"),
                variant: try json.decodeIfPresent(String.self, at: "variant"))
        } catch let failure as JSONDecodingError {
            throw failure
        } catch {
            /* RenderKeyError: a name that is no token. */
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "design.renderKey")))
        }
    }

    /// Writes the key.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("surface", .string(surface)), DesignJSON.member("state", .string(state)),
            DesignJSON.member("appearance", .string(appearance.rawValue)), DesignJSON.member("contrast", .string(contrast.rawValue)),
            DesignJSON.member("size", size.jsonValue()), DesignJSON.member("variant", ifPresent: variant.map(JSONValue.string)),
        ])
    }
}

/// Display options in JSON: the four flags as `on` or `off`.
extension DesignDisplayOptions: JSONCodable {
    /// Reads the options.
    package init(json: JSONView) throws(JSONDecodingError) {
        reduceTransparency = try DesignJSON.enumeration(DisplayFlag.self, at: "reduceTransparency", of: json)
        increaseContrast = try DesignJSON.enumeration(DisplayFlag.self, at: "increaseContrast", of: json)
        reduceMotion = try DesignJSON.enumeration(DisplayFlag.self, at: "reduceMotion", of: json)
        differentiateWithoutColour = try DesignJSON.enumeration(DisplayFlag.self, at: "differentiateWithoutColour", of: json)
    }

    /// Writes the options.
    package func jsonValue() -> JSONValue {
        [
            "reduceTransparency": .string(reduceTransparency.rawValue), "increaseContrast": .string(increaseContrast.rawValue),
            "reduceMotion": .string(reduceMotion.rawValue), "differentiateWithoutColour": .string(differentiateWithoutColour.rawValue),
        ]
    }
}
