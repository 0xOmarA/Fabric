import Foundation

/// The target graph of the checked-in manifest as SwiftPM evaluates it (`swift package dump-package` of a copy placed
/// alone in a scratch folder), so the manifest tests check what SwiftPM computed and not the manifest's text.
struct EvaluatedManifest {
    /// Every target's direct dependencies by target name, the implicit ones of BB G1 included.
    let dependencies: [String: [String]]
    /// The names of the test targets.
    let testTargets: Set<String>
    /// The names of the regular (library) targets, test support included.
    let regularTargets: Set<String>
    /// The names of the executable targets.
    let executableTargets: Set<String>
    /// The names of the binary targets (the vendored WebRTC framework).
    let binaryTargets: Set<String>
    /// The SwiftPM resources of every target that has any, as `<rule> <path>` (`process Design/Symbols.xcassets`).
    let resources: [String: [String]]
    /// `dump-package`'s output as it printed it, which `scripts/affected.py --graph` reads.
    let dump: Data

    /// The checked-in `Package.swift` as SwiftPM evaluates it. The manifest does not change while a test process
    /// runs and one evaluation costs a `swift package` run, so the process evaluates it once, in the scratch scope
    /// of the first test that asks, and every graph test reads that one result; the caller's suite must carry the
    /// `.scratchDirectory` trait.
    static func checkedIn() async throws -> EvaluatedManifest {
        try await checkedInOnce.value()
    }

    /// The one evaluation of the checked-in manifest per process, started by whichever test asks first.
    private static let checkedInOnce = ProcessOnce { try await evaluateCheckedIn() }

    /// Evaluates the checked-in `Package.swift` with `dump-package` of a copy placed alone in a scratch folder.
    private static func evaluateCheckedIn() async throws -> EvaluatedManifest {
        let scratch = try Tooling.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let manifest = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Package.swift"), encoding: .utf8)
        try manifest.write(to: scratch.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/env"), arguments: ["swift", "package", "--package-path", scratch.path(), "dump-package"])
        let dump = Data(result.standardOutput.utf8)
        let package = try JSONDecoder().decode(DumpedPackage.self, from: dump)
        return EvaluatedManifest(
            dependencies: Dictionary(uniqueKeysWithValues: package.targets.map { ($0.name, $0.dependencies.flatMap(\.names)) }),
            testTargets: Set(package.targets.filter { $0.type == "test" }.map(\.name)),
            regularTargets: Set(package.targets.filter { $0.type == "regular" }.map(\.name)),
            executableTargets: Set(package.targets.filter { $0.type == "executable" }.map(\.name)),
            binaryTargets: Set(package.targets.filter { $0.type == "binary" }.map(\.name)),
            resources: Dictionary(
                uniqueKeysWithValues: package.targets.compactMap { target in
                    let listed = (target.resources ?? []).map { "\($0.rule.keys.sorted().joined(separator: "+")) \($0.path)" }
                    return listed.isEmpty ? nil : (target.name, listed)
                }),
            dump: dump)
    }

    /// Every target reachable from `root`, `root` included.
    func closure(of root: String) -> Set<String> {
        var seen: Set<String> = []
        var stack = [root]
        while let next = stack.popLast() {
            guard seen.insert(next).inserted else {
                continue
            }
            stack.append(contentsOf: dependencies[next] ?? [])
        }
        return seen
    }
}

/// The part of `dump-package`'s output the graph needs.
private struct DumpedPackage: Decodable {
    /// The targets.
    let targets: [DumpedTarget]
}

/// One target of `dump-package`.
private struct DumpedTarget: Decodable {
    /// Its name.
    let name: String
    /// Its kind as SwiftPM names it: `regular`, `executable`, `test` or `binary`.
    let type: String
    /// Its dependencies.
    let dependencies: [DumpedDependency]
    /// Its resources, when it lists any.
    let resources: [DumpedResource]?
}

/// One resource of a target: `{"path": "Resources/Fonts", "rule": {"copy": {}}}`.
private struct DumpedResource: Decodable {
    /// The path inside the target's folder.
    let path: String
    /// The rule, as an object with one key (`process`, `copy`, `embedInCode`).
    let rule: [String: EmptyRule]
}

/// The empty object a resource rule's key holds (a `process` rule's localisation is not used here).
private struct EmptyRule: Decodable {}

/// One dependency entry, `{"target": [name, condition]}` or `{"byName": [name, condition]}`.
private struct DumpedDependency: Decodable {
    /// The names it lists.
    let names: [String]

    /// Decodes the string elements of whichever keyed array the entry holds.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        names = try container.allKeys.flatMap { key in
            try container.decode([NameElement].self, forKey: key).compactMap(\.name)
        }
    }
}

/// Any key of a JSON object.
private struct AnyKey: CodingKey {
    /// The key's text.
    let stringValue: String
    /// No integer keys.
    let intValue: Int? = nil

    /// A key of `stringValue`.
    init(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Integer keys are not used.
    init?(intValue: Int) {
        nil
    }
}

/// One element of a dependency's array: the target's name, or a condition that is not a name.
private struct NameElement: Decodable {
    /// The name, when the element is a string.
    let name: String?

    /// Reads a string element; any other element has no name.
    init(from decoder: any Decoder) throws {
        name = try? decoder.singleValueContainer().decode(String.self)
    }
}
