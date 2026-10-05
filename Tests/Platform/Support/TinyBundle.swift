import Foundation

/// A minimal application bundle for the signing checks of `scripts/bundle.sh`: an `Info.plist`, a copy of
/// `/usr/bin/true` as its executable and, optionally, a launch-agent plist.
///
/// Signing a full Fabric bundle needs a second SwiftPM build, which a unit test must not start while the outer
/// `swift test` holds the build folder; the signing and verification steps do not depend on what the executable
/// contains, so a tiny bundle exercises exactly the code a real assembly runs.
struct TinyBundle {
    /// The bundle folder (`…/Tiny.app`).
    let url: URL
    /// Its `CFBundleIdentifier`.
    let identifier: String

    /// Creates the bundle in a fresh scratch folder, with the launch-agent arguments given (none: no plist).
    static func make(agentArguments: [String]? = nil) throws(PlatformCheckError) -> TinyBundle {
        let identifier = "app.fabric.mac.platformtest.signing"
        let url = try Repository.scratchFolder(named: "tiny-bundle").appending(path: "Tiny.app", directoryHint: .isDirectory)
        let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
        let info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "Tiny", "CFBundlePackageType": "APPL",
            "CFBundleName": "Tiny", "CFBundleVersion": "1",
        ]
        do {
            try FileManager.default.createDirectory(
                at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
            try FileManager.default.copyItem(
                at: URL(filePath: "/usr/bin/true"), to: contents.appending(path: "MacOS/Tiny"))
            if let agentArguments {
                let agents = contents.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
                let agent: [String: Any] = [
                    "Label": "\(identifier).agent", "BundleProgram": "Contents/MacOS/Fabric",
                    "ProgramArguments": agentArguments,
                ]
                try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
                    .write(to: agents.appending(path: "\(identifier).agent.plist"))
            }
        } catch {
            throw .fileFailed("cannot create the tiny bundle: \(error)")
        }
        return TinyBundle(url: url, identifier: identifier)
    }

    /// Signs the bundle ad hoc directly with `codesign`, as an unlisted ad-hoc build would be.
    func signAdHoc() throws(PlatformCheckError) {
        try Processes.tool("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", identifier, url.path()])
    }

    /// The designated requirement `codesign -dr -` prints for the bundle.
    func designatedRequirement() throws(PlatformCheckError) -> String {
        try Processes.tool("/usr/bin/codesign", ["-dr", "-", url.path()]).standardOutput
    }
}
