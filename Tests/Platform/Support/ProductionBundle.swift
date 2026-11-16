import Foundation

/// The real production bundle as `scripts/bundle.sh` assembles it (backbone 1.4; PN 1.2.1, 1.2.2): the release channel's
/// `Fabric.app` with the one `Fabric` executable, signed with the Apple Development identity of `Identity.plist`.
///
/// `bundle.sh` compiles it as the release channel through its own build's environment (`FABRIC_BUILD_CHANNEL`, which
/// `Package.swift` turns into a compiler setting of FabricCore); no file of the checkout changes. The SwiftPM build of
/// the assembly uses a build folder of its own, `build/production-swiftpm`, because the outer `swift test` holds the
/// lock of its own build folder; that folder is kept between runs, so only the first assembly compiles everything. The
/// bundle itself goes to a folder of the running test's scratch scope and is deleted with it, and it is never launched
/// or registered with LaunchServices.
enum ProductionBundle {
    /// The build folder of every assembly these checks make.
    static let buildFolder = Repository.root.appending(path: "build/production-swiftpm", directoryHint: .isDirectory)

    /// Assembles the production bundle into `output` and returns its path and the script's outcome.
    static func assemble(into output: URL, extra: [String] = []) throws(PlatformCheckError) -> AssembledBundle {
        let outcome = try Processes.script(
            "bundle.sh", ["--channel", "release", "--output", output.path(percentEncoded: false), "--scratch-path", buildFolder.path(percentEncoded: false)] + extra)
        return AssembledBundle(app: output.appending(path: "Fabric.app", directoryHint: .isDirectory), outcome: outcome)
    }

    /// The designated requirement of the bundle at `app` (`codesign -dr -`).
    static func designatedRequirement(of app: URL) throws(PlatformCheckError) -> String {
        let outcome = try Processes.tool("/usr/bin/codesign", ["-dr", "-", app.path(percentEncoded: false)])
        return outcome.standardOutput + outcome.standardError
    }
}

/// One assembly's result.
struct AssembledBundle: Sendable {
    /// Where the bundle is when the assembly succeeded.
    let app: URL
    /// What `bundle.sh` printed and returned.
    let outcome: ProcessOutcome
}
