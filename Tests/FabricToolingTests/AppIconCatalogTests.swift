import FabricTestScratchTesting
import Foundation
import Testing

/// The app icon step of `scripts/bundle-app.sh` (ES 1.12 step 4, E15, owner decision 14): the Icon Composer document
/// `Packaging/AppIcon.icon` compiled by Xcode's actool into a scratch bundle's `Contents/Resources`, unattended (no
/// signing, no LaunchServices, no window).
@Suite(.scratchDirectory, .timeLimit(.minutes(3)))
struct AppIconCatalogTests {
    /// `app_icon` writes `Assets.car` whose `AppIcon` has an icon image stack for the default (Aqua) and the dark
    /// appearance, a static `AppIcon.icns` holding every size from 16 to 1024 pixels, and names the icon `AppIcon` in
    /// both `CFBundleIconName` and `CFBundleIconFile` of the bundle's `Info.plist`.
    @Test func iconStepCompilesTheIconDocumentWithBothAppearances() async throws {
        // Arrange
        let app = try AppIconBundle.make()

        // Act
        let step = try await AppIconBundle.runIconStep(on: app)
        let catalog = try await AppIconBundle.catalogEntries(of: app.appending(path: "Contents/Resources/Assets.car"))
        let icnsSizes = try AppIconBundle.pixelSizes(ofIcns: app.appending(path: "Contents/Resources/AppIcon.icns"))
        let iconName = try await AppIconBundle.plistValue("CFBundleIconName", of: app)
        let iconFile = try await AppIconBundle.plistValue("CFBundleIconFile", of: app)

        // Assert
        #expect(step.status == 0, "\(step.standardError)")
        let stacks = Set(catalog.filter { $0.name == "AppIcon" && $0.type == "IconImageStack" }.compactMap(\.appearance))
        #expect(stacks.isSuperset(of: ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"]))
        #expect(icnsSizes.isSuperset(of: [16, 32, 64, 128, 256, 512, 1024]))
        #expect(iconName == "AppIcon")
        #expect(iconFile == "AppIcon")
    }
}

/// A scratch bundle for the icon step and readers of what it wrote.
enum AppIconBundle {
    /// One entry of `assetutil --info`.
    struct CatalogEntry: Equatable {
        /// The asset's name.
        let name: String?
        /// The asset's type.
        let type: String?
        /// The appearance it is for.
        let appearance: String?
    }

    /// A bundle with `Contents/Info.plist` from the app template and an empty `Contents/Resources`.
    static func make() throws -> URL {
        let app = try Tooling.makeScratchDirectory().appending(path: "Fabric.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: Tooling.repositoryRoot.appending(path: "Packaging/Info.plist.template"), to: contents.appending(path: "Info.plist"))
        return app
    }

    /// Sources `scripts/bundle-app.sh` the way `scripts/bundle.sh` does and runs its `app_icon` step on `app`.
    static func runIconStep(on app: URL) async throws -> ProcessResult {
        try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: ["-c", "source \"$1\" && app_icon \"$2\"", "icon-step", Tooling.script("bundle-app.sh").path(percentEncoded: false), app.path(percentEncoded: false)],
            environment: ["REPO_ROOT": Tooling.repositoryRoot.path(percentEncoded: false)])
    }

    /// The entries `assetutil --info` lists for a compiled catalog.
    static func catalogEntries(of catalog: URL) async throws -> [CatalogEntry] {
        let result = try await Tooling.run(URL(filePath: "/usr/bin/xcrun"), arguments: ["assetutil", "--info", catalog.path(percentEncoded: false)])
        guard result.status == 0, let data = result.standardOutput.data(using: .utf8),
            let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            throw ToolingError.runnerCallsUnexpected("assetutil --info failed: \(result.standardError)")
        }
        return entries.map {
            CatalogEntry(name: $0["Name"] as? String, type: $0["AssetType"] as? String, appearance: $0["Appearance"] as? String)
        }
    }

    /// The pixel sizes an `.icns` file holds, read from its element types (Apple's icns format: a 4-byte type and a
    /// 4-byte big-endian length per element after the 8-byte header).
    static func pixelSizes(ofIcns file: URL) throws -> Set<Int> {
        let bytes = [UInt8](try Data(contentsOf: file))
        let sizes: [String: Int] = [
            "icp4": 16, "is32": 16, "ic04": 16, "icp5": 32, "il32": 32, "ic05": 32, "ic11": 32, "ic12": 64, "icp6": 64, "ic07": 128,
            "it32": 128, "ic13": 256, "ic08": 256, "ic14": 512, "ic09": 512, "ic10": 1024,
        ]
        var found: Set<Int> = []
        var offset = 8
        while offset + 8 <= bytes.count {
            let type = String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
            let length = bytes[(offset + 4)..<(offset + 8)].reduce(0) { $0 << 8 | Int($1) }
            guard length >= 8 else {
                break
            }
            if let size = sizes[type] {
                found.insert(size)
            }
            offset += length
        }
        return found
    }

    /// A string value of the bundle's `Info.plist`.
    static func plistValue(_ key: String, of app: URL) async throws -> String {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/plutil"), arguments: ["-extract", key, "raw", "-o", "-", app.appending(path: "Contents/Info.plist").path(percentEncoded: false)])
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
