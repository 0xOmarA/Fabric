internal import FabricAccount
internal import FabricCore
internal import Foundation

/// The release feed's digest identifies the download. The running app's Apple-anchored signing team and bundle
/// identifier establish who may replace it. Strict validation covers resources, nested code and every slice.
struct SignedUpdateBundle: UpdateBundleValidating {
    let bundleID: String
    let suite: String?
    private let requirement: String

    init(bundleID: String, suite: String? = nil) throws {
        guard let team = InstalledCodeSignature.runningTeam(identifier: bundleID), team.utf8.count == 10,
              team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              bundleID.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 45 })
        else { throw UpdateProblem.couldNotVerify }
        self.bundleID = bundleID
        self.suite = suite
        requirement = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    func validate(_ bundle: URL) throws -> UpdateBundle {
        guard InstalledCodeSignature.verifies(bundle, requirement: requirement) else { throw UpdateProblem.couldNotVerify }

        let contents = bundle.appending(path: "Contents")
        let info = try PropertyListDecoder().decode(Metadata.self, from: Data(contentsOf: contents.appending(path: "Info.plist")))
        guard info.CFBundleIdentifier == bundleID, info.FabricTestSuite == suite, info.CFBundleExecutable == "Fabric",
              let version = UpdateVersion(info.CFBundleShortVersionString), let build = UInt64(info.CFBundleVersion), build > 0,
              FileManager.default.isExecutableFile(atPath: contents.appending(path: "MacOS/Fabric").path) else {
            throw UpdateProblem.couldNotVerify
        }
        _ = try BundleBuildReader.stamp(of: info.FabricBuildID)
        let label = bundleID + ".agent"
        let plist = contents.appending(path: "Library/LaunchAgents/\(label).plist")
        let job = try PropertyListDecoder().decode(AgentJob.self, from: Data(contentsOf: plist))
        guard job.Label == label, job.BundleProgram == "Contents/MacOS/Fabric",
              job.ProgramArguments == ["Contents/MacOS/Fabric", LaunchRole.agentArgument], job.KeepAlive else {
            throw UpdateProblem.couldNotVerify
        }
        return UpdateBundle(stamp: info.FabricBuildID, version: version, build: build)
    }

    private struct Metadata: Decodable {
        let CFBundleIdentifier: String
        let CFBundleExecutable: String
        let FabricTestSuite: String?
        let FabricBuildID: String
        let CFBundleShortVersionString: String
        let CFBundleVersion: String
    }

    private struct AgentJob: Decodable {
        let Label: String
        let BundleProgram: String
        let ProgramArguments: [String]
        let KeepAlive: Bool
    }
}
