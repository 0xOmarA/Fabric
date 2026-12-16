import FabricJSON
import Foundation

enum SnapshotAppearance: String, Sendable, CaseIterable {
    case light, dark
}

enum DesignContrast: String, Sendable, CaseIterable {
    case standard, high
}

struct DesignDisplayOptions: Sendable, Hashable {
    let reduceTransparency: DisplayFlag
    let increaseContrast: DisplayFlag
    let reduceMotion: DisplayFlag
    let differentiateWithoutColour: DisplayFlag

    static let standard = DesignDisplayOptions(reduceTransparency: .off, increaseContrast: .off, reduceMotion: .off, differentiateWithoutColour: .off)
}

enum DisplayFlag: Sendable {
    case on, off
}

struct RenderKey: Sendable, Hashable {
    let surface: String
    let state: String
    let appearance: SnapshotAppearance
    let contrast: DesignContrast
    let size: DesignSize
    let variant: String?

    init(
        surface: String, state: String, appearance: SnapshotAppearance, contrast: DesignContrast = .standard, size: DesignSize = .standard,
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

    var fileName: String {
        [state, appearance.rawValue, contrast.rawValue, size.token, variant].compactMap(\.self).joined(separator: ".") + ".png"
    }

    func pngURL(in run: URL) -> URL {
        run.appending(path: surface, directoryHint: .isDirectory).appending(path: fileName, directoryHint: .notDirectory)
    }

    /// Only the review index needs these fields on disk. Full view snapshots stay in the test process.
    var metadata: JSONValue {
        let descriptor: JSONValue = [
            "surface": .string(surface), "state": .string(state),
            "appearance": .string(appearance.rawValue), "contrast": .string(contrast.rawValue),
            "size": ["width": .number(JSONNumber(size.width)), "height": .number(JSONNumber(size.height))],
            "variant": variant.map(JSONValue.string) ?? .null,
        ]
        return ["render": descriptor]
    }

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

enum RenderKeyPart: String, Sendable, Equatable {
    case surface
    case state
    case variant
}

enum RenderKeyError: Error, Sendable, Equatable {
    case notAToken(part: RenderKeyPart, text: String)
}

struct RenderRunFolder: Sendable, Equatable {
    let url: URL
}
