import FabricTestScratchTesting
import Foundation
import Testing

/// The app icon step of `scripts/bundle-app.sh` (ES 1.12 step 4, E15): its checks of what Xcode's actool compiled, run on
/// inputs these tests make (no actool: a loaded run once left a catalogue no reader could open, UNSTABLE-8), and the
/// sources it compiles. `app_icon_stacks` reads AppIcon's stacks from an `assetutil --info` listing, `app_icon_sizes` an
/// `.icns` file's sizes; every bundle build fails without the light and dark stacks or a size from 16 to 1024 pixels.
/// `Packaging/Assets.xcassets` holds DESIGN.md 2.6.7's four accent values and FabricUI's `Symbols.xcassets` the four
/// custom symbols of 2.8, which the step finds in the compiled catalogue by name.
@Suite(.scratchDirectory)
struct AppIconSourcesTests {
    /// The entries of a catalogue listing as `assetutil --info` prints them: AppIcon's dark and light stacks, each with a
    /// layer of its own name, a tintable stack, and a stack of another asset.
    static let listing = """
        [
          {
            "AssetStorageVersion" : "Xcode 26",
            "Platform" : "macosx"
          },
          {
            "Appearance" : "NSAppearanceNameDarkAqua",
            "AssetType" : "IconImageStack",
            "Layers" : [
              {
                "LayerOpacity" : 1,
                "Name" : "AppIcon_Assets\\/system-dark"
              }
            ],
            "Name" : "AppIcon",
            "RenditionName" : "AppIcon.iconstack"
          },
          {
            "Appearance" : "NSAppearanceNameAqua",
            "AssetType" : "IconImageStack",
            "Layers" : [
              {
                "Name" : "AppIcon_Assets\\/system"
              }
            ],
            "Name" : "AppIcon"
          },
          {
            "Appearance" : "ISAppearanceTintable",
            "AssetType" : "IconImageStack",
            "Name" : "AppIcon"
          },
          {
            "Appearance" : "NSAppearanceNameDarkAqua",
            "AssetType" : "IconImageStack",
            "Layers" : [
              {
                "Name" : "AppIcon"
              }
            ],
            "Name" : "OtherIcon"
          }
        ]
        """

    /// The iconset file names of every size from 16 to 1024 pixels, with the pixels each holds.
    static let everySize: [(name: String, pixels: Int)] = [
        ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
        ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024),
    ]

    /// Runs `body` with `scripts/bundle-app.sh` sourced and `arguments` as `$1`…; its status and standard output.
    static func script(_ body: String, _ arguments: [String]) async throws -> ProcessResult {
        let lines = [
            "set -uo pipefail",
            "REPO_ROOT='\(Tooling.repositoryRoot.path(percentEncoded: false))'",
            "source \"$REPO_ROOT/scripts/bundle-app.sh\"",
            body,
        ]
        return try await Tooling.run(URL(filePath: "/bin/bash"), arguments: ["-c", lines.joined(separator: "\n"), "bash"] + arguments)
    }

    /// An `.icns` file compiled by iconutil from an iconset of `names`, each the checked-in 1024 pixel icon scaled by sips
    /// to its pixels.
    static func icns(holding names: [(name: String, pixels: Int)]) async throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let iconset = folder.appending(path: "AppIcon.iconset", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        let source = Tooling.repositoryRoot.appending(path: "Packaging/AppIcon-1024.png").path(percentEncoded: false)
        for (name, pixels) in names {
            let out = iconset.appending(path: "\(name).png").path(percentEncoded: false)
            let scaled = try await Tooling.run(URL(filePath: "/usr/bin/sips"), arguments: ["-z", "\(pixels)", "\(pixels)", source, "--out", out])
            try #require(scaled.status == 0, "\(scaled.standardError)")
        }
        let file = folder.appending(path: "AppIcon.icns")
        let made = try await Tooling.run(
            URL(filePath: "/usr/bin/iconutil"),
            arguments: ["--convert", "icns", "--output", file.path(percentEncoded: false), iconset.path(percentEncoded: false)])
        try #require(made.status == 0, "\(made.standardError)")
        return file
    }

    /// `app_icon_stacks` lists the appearances of AppIcon's own stacks, light, dark and tintable, and neither a layer
    /// named AppIcon inside another asset's stack nor that asset's appearance.
    @Test func stacksAreReadFromTheCataloguesListing() async throws {
        // Arrange
        let listing = Self.listing

        // Act
        let read = try await Self.script("app_icon_stacks \"$1\"", [listing])

        // Assert
        #expect(read.status == 0, "\(read.standardError)")
        #expect(read.standardOutput.split(separator: "\n") == ["NSAppearanceNameDarkAqua", "NSAppearanceNameAqua", "ISAppearanceTintable"])
    }

    /// A listing whose first AppIcon stack, the dark one, is an icon image lists only the light and tintable stacks, so
    /// the step's check names the dark one.
    @Test func aListingWithoutTheDarkStackListsOnlyTheLight() async throws {
        // Arrange
        let stack = try #require(Self.listing.range(of: "\"AssetType\" : \"IconImageStack\""))
        let listing = Self.listing.replacingCharacters(in: stack, with: "\"AssetType\" : \"Icon Image\"")

        // Act
        let read = try await Self.script("app_icon_stacks \"$1\"", [listing])

        // Assert
        #expect(read.standardOutput.split(separator: "\n") == ["NSAppearanceNameAqua", "ISAppearanceTintable"])
    }

    /// `app_icon_sizes` reads every size from 16 to 1024 pixels out of an icon file that holds them all, the @2x images
    /// at twice their name's size.
    @Test func everySizeIsReadFromAnIconFile() async throws {
        // Arrange
        let file = try await Self.icns(holding: Self.everySize)

        // Act
        let read = try await Self.script("app_icon_sizes \"$1\"", [file.path(percentEncoded: false)])

        // Assert
        #expect(read.status == 0, "\(read.standardError)")
        #expect(read.standardOutput.split(separator: "\n") == ["16", "32", "64", "128", "256", "512", "1024"])
    }

    /// An icon file without its 1024 pixel image reads without 1024, and a file iconutil cannot read fails the read.
    @Test func aMissingSizeOrAnUnreadableFileIsSeen() async throws {
        // Arrange
        let file = try await Self.icns(holding: Self.everySize.filter { $0.pixels != 1024 })
        let unreadable = try Tooling.makeScratchDirectory().appending(path: "AppIcon.icns")
        try Data("not an icon".utf8).write(to: unreadable)

        // Act
        let read = try await Self.script("app_icon_sizes \"$1\"", [file.path(percentEncoded: false)])
        let failed = try await Self.script("app_icon_sizes \"$1\"", [unreadable.path(percentEncoded: false)])

        // Assert
        #expect(read.standardOutput.split(separator: "\n") == ["16", "32", "64", "128", "256", "512"])
        #expect(failed.status != 0)
    }

    /// The accent colour set holds DESIGN.md 2.6.7's four `accent` values: standard, dark, Increase Contrast and both.
    @Test func accentColourHoldsItsFourValues() throws {
        // Arrange
        let url = Tooling.repositoryRoot.appending(path: "Packaging/Assets.xcassets/AccentColor.colorset/Contents.json")

        // Act
        let set = try JSONDecoder().decode(ColourSet.self, from: Data(contentsOf: url))
        let values = Dictionary(uniqueKeysWithValues: set.colors.map { entry in
            let appearances = (entry.appearances ?? []).map { "\($0.appearance)=\($0.value)" }.sorted().joined(separator: ",")
            let rgb = [entry.color.components.red, entry.color.components.green, entry.color.components.blue].reduce(0) { $0 << 8 | (Int($1.dropFirst(2), radix: 16) ?? -1) }
            return (appearances, rgb)
        })

        // Assert
        #expect(
            values == ["": 0x1264A3, "luminosity=dark": 0x1D9BD1, "contrast=high": 0x0B4F84, "contrast=high,luminosity=dark": 0x5CC0E6],
            "\(values.mapValues { String($0, radix: 16) })")
        #expect(set.colors.allSatisfy { $0.color.colorSpace == "srgb" && $0.color.components.alpha == "1.000" })
    }

    /// FabricUI's symbol catalogue holds exactly the four custom symbols of DESIGN.md 2.8, each a symbol set with its own
    /// SVG, which the icon step then requires by name in the compiled catalogue.
    @Test func theFourCustomSymbolsAreInTheirCatalogue() throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "Sources/FabricUI/Design/Symbols.xcassets")

        // Act
        let sets = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasSuffix(".symbolset") }.sorted()
        let withoutTheirSVG = sets.filter { set in
            let name = String(set.dropLast(".symbolset".count))
            return !FileManager.default.fileExists(atPath: folder.appending(path: "\(set)/\(name).svg").path(percentEncoded: false))
        }

        // Assert
        #expect(sets == ["fabric.face.smiling.badge.plus.symbolset", "fabric.face.smiling.symbolset", "fabric.shield.dotted.symbolset", "fabric.slash.square.symbolset"])
        #expect(withoutTheirSVG.isEmpty, "\(withoutTheirSVG)")
    }
}

/// The parts of an asset catalogue's colour set these tests read.
struct ColourSet: Decodable {
    /// One appearance a colour is for.
    struct Appearance: Decodable {
        /// The trait: luminosity or contrast.
        let appearance: String
        /// Its value: dark or high.
        let value: String
    }

    /// The colour's components as written, hexadecimal for the channels.
    struct Components: Decodable {
        /// Red, "0x12".
        let red: String
        /// Green.
        let green: String
        /// Blue.
        let blue: String
        /// Alpha, "1.000".
        let alpha: String
    }

    /// The colour of one entry.
    struct Colour: Decodable {
        /// The colour space.
        let colorSpace: String
        /// The components.
        let components: Components

        /// The keys as the catalogue writes them.
        enum CodingKeys: String, CodingKey {
            case colorSpace = "color-space"
            case components
        }
    }

    /// One entry: the appearances it is for (none for the standard one) and its colour.
    struct Entry: Decodable {
        /// The appearances.
        let appearances: [Appearance]?
        /// The colour.
        let color: Colour
    }

    /// The entries.
    let colors: [Entry]
}
