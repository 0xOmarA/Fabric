import Foundation

/// Locations the platform checks use.
enum Repository {
    /// The repository root, derived from the location of this file.
    static let root: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The checked-in launch-agent plist template (backbone 1.4.1).
    static let agentTemplate = root.appending(path: "Packaging/agent.plist.template")

    /// The checked-in identity file.
    static let identityPlist = root.appending(path: "Packaging/Identity.plist")

    /// The folder of the skeleton sources that W0-11 compiles.
    static let skeletonFixtures = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Fixtures/Skeleton", directoryHint: .isDirectory)

    /// The SwiftPM build products folder of this test run: the folder holding the test bundle, where SwiftPM
    /// also puts the `Fabric` executable it built.
    static var buildProducts: URL {
        Bundle(for: ProductsMarker.self).bundleURL.deletingLastPathComponent()
    }

    /// The folder of this run's artefacts: `FABRIC_RUN_DIR` from `scripts/test.sh`, else a fresh temporary
    /// folder.
    static let runDirectory: URL = {
        if let run = ProcessInfo.processInfo.environment["FABRIC_RUN_DIR"] {
            return URL(filePath: run, directoryHint: .isDirectory)
        }
        return FileManager.default.temporaryDirectory
            .appending(path: "fabric-platform-run-\(UUID().uuidString)", directoryHint: .isDirectory)
    }()

    /// A fresh empty folder under the system temporary directory.
    static func scratchDirectory() throws(PlatformCheckError) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "fabric-platform-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw .fileFailed("cannot create \(url.path()): \(error)")
        }
        return url
    }

    /// The `ProgramArguments` array of a launch-agent plist.
    static func programArguments(of plist: URL) throws(PlatformCheckError) -> [String] {
        do {
            return try PropertyListDecoder().decode(AgentPlist.self, from: Data(contentsOf: plist)).programArguments
        } catch {
            throw .fileFailed("cannot read ProgramArguments of \(plist.path()): \(error)")
        }
    }

    /// One string value of a property list at `plist`, by top-level key.
    static func plistString(_ key: String, in plist: URL) throws(PlatformCheckError) -> String {
        let entries: [String: String]
        do {
            entries = try PropertyListDecoder().decode(StringEntries.self, from: Data(contentsOf: plist)).entries
        } catch {
            throw .fileFailed("cannot read \(plist.path()): \(error)")
        }
        guard let value = entries[key] else {
            throw .fileFailed("\(plist.path()) has no string \(key)")
        }
        if key == "SigningIdentity", value.isEmpty {
            if let configured = ProcessInfo.processInfo.environment["FABRIC_SIGNING_IDENTITY"], !configured.isEmpty {
                return configured
            }
            let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/fabric/signing-identity")
            do {
                return try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                throw .fileFailed("Set FABRIC_SIGNING_IDENTITY or configure the local signing identity.")
            }
        }
        return value
    }
}

/// The part of a launch-agent plist the checks read.
private struct AgentPlist: Decodable {
    /// The `ProgramArguments` array.
    let programArguments: [String]

    /// Property-list key names.
    enum CodingKeys: String, CodingKey {
        /// `ProgramArguments`.
        case programArguments = "ProgramArguments"
    }
}

/// The top-level string values of a property list; values of other types are skipped.
private struct StringEntries: Decodable {
    /// The string values by key.
    let entries: [String: String]

    /// Decodes every top-level key whose value is a string.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        entries = Dictionary(
            uniqueKeysWithValues: container.allKeys.compactMap { key in
                (try? container.decode(String.self, forKey: key)).map { (key.stringValue, $0) }
            })
    }
}

/// A coding key for any string.
private struct AnyKey: CodingKey {
    /// The key text.
    let stringValue: String
    /// Never an integer key.
    var intValue: Int? { nil }

    /// A key for `stringValue`.
    init(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Integer keys do not occur in a property-list dictionary.
    init?(intValue: Int) {
        nil
    }
}

/// A class of the test bundle, so `Bundle(for:)` finds the bundle and with it the build products folder.
final class ProductsMarker {}
