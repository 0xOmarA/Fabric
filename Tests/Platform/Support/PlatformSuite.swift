import Foundation

/// Whether the opt-in `platform` suite runs, and where its observations are recorded.
///
/// The checks register a launchd job, post notifications and touch the login keychain on the owner's Mac, so they
/// run only when `scripts/test.sh platform --opt-in` sets `FABRIC_OPT_IN_SUITE=platform`, with the owner present
/// and the scratch identifier authorised once (PN 0.3). Each check records what it observed under
/// `<run>/platform-facts/<check>.json`, which the owner turns into the facts F-PN16 onward and REQUIREMENTS'
/// "Verified platform behaviour"; outcomes that set a primary branch rather than pass or fail (W0-7, W0-9, W0-12,
/// W0-6 b, K13's shell write) are recorded there and asserted only to be one of the designed branches.
enum PlatformSuite {
    /// True only inside the opted-in platform suite.
    static var isOptedIn: Bool {
        ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "platform"
    }

    /// Writes one check's observations.
    static func recordFacts(_ check: String, _ values: [String: String]) throws(PlatformCheckError) {
        let folder = Repository.runDirectory.appending(path: "platform-facts", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: folder.appending(path: "\(check).json"))
        } catch {
            throw .fileFailed("cannot record the facts of \(check): \(error)")
        }
    }
}
