import Foundation

/// Whether the opt-in `platform` suite runs, and where its observations are recorded.
///
/// The checks register a launchd job, post notifications, touch the login keychain and change notification, Login
/// Items and Focus settings on the owner's Mac (restoring each one), so they run only when
/// `scripts/test.sh platform --opt-in` sets `FABRIC_OPT_IN_SUITE=platform`. They run unattended: every interface
/// step goes through `FabricTestDriver` (PN 4.2), which needs one Accessibility grant, and the driver also
/// answers the scratch identifier's notification permission prompt. Each check records what it observed under
/// `<run>/platform-facts/<check>.json`, which `scripts/test.sh` merges into `summary.json` and which become the
/// facts F-PN16 onward and REQUIREMENTS' "Verified platform behaviour"; outcomes that set a primary branch rather
/// than pass or fail (W0-1 to W0-5, W0-7 to W0-10, W0-12, W0-6 b, K13's shell write, the Focus and permission
/// behaviour) are recorded there and asserted only to be one of the designed branches.
enum PlatformSuite {
    /// True only inside the opted-in platform suite.
    static var isOptedIn: Bool {
        ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "platform"
    }

    /// Writes one check's observations as pretty-printed JSON with sorted keys.
    static func recordFacts(_ check: String, _ facts: some Encodable) throws(PlatformCheckError) {
        let folder = Repository.runDirectory.appending(path: "platform-facts", directoryHint: .isDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(facts).write(to: folder.appending(path: "\(check).json"))
        } catch {
            throw .fileFailed("cannot record the facts of \(check): \(error)")
        }
    }
}
