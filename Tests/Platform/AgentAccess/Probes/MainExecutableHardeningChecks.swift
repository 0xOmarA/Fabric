import Foundation
import Testing

extension PlatformChecks.AgentAccessProbes {
    /// AA-P5's main-executable leg, which gates W12.9 (CR-W12-58, CR-W12-88): the `Fabric` executable this run built,
    /// in a scratch bundle beside a copy of the vendored WebRTC framework, started with `--self-test webrtc` (ES-S2: a
    /// peer connection and an offer through the app role's call engine) and `DYLD_INSERT_LIBRARIES` naming a library
    /// that leaves a marker when it loads. Four signatures, each with the platform identity:
    ///
    /// | Variant | Framework | App | Expected |
    /// |---------|-----------|-----|----------|
    /// | `notHardened` (control) | re-signed | no hardened runtime | the self-test passes; the library loads |
    /// | `hardened` | re-signed | `bundle.sh sign`: hardened runtime, `Packaging/Fabric.entitlements` | passes; the library does not load |
    /// | `hardenedWithoutLibraryValidation` | re-signed | hardened, plus `disable-library-validation` | passes; the library does not load |
    /// | `vendorFramework` (control) | as vendored (ad hoc, no Team ID) | hardened | dyld refuses the framework |
    ///
    /// So `disable-library-validation` is needed only if `hardened` fails while `hardenedWithoutLibraryValidation`
    /// passes, and the two controls show the probe can see an inserted library load and library validation refuse.
    @Test func insertedLibrariesAreIgnoredByTheHardenedMainExecutable() throws {
        // Arrange
        let facts = try FactRecord("AA-P5-main")
        let folder = try Repository.scratchFolder(named: "hardened-main")
        let library = try MainExecutableProbe.insertLibrary(in: folder)
        let identity = try ScratchIdentity.standard.signingIdentity()
        let variants = try MainExecutableProbe.Variant.allCases.map { variant in
            try MainExecutableProbe.assemble(variant, in: folder, identity: identity)
        }
        defer { variants.forEach { $0.remove() } }

        // Act
        let outcomes = try Processes.runTogether(variants.map { $0.launch(inserting: library) })
        let runs = zip(variants, outcomes).map { variant, outcome in variant.run(from: outcome) }
        for run in runs {
            try facts.note(run.variant.rawValue, run)
        }
        let byVariant = Dictionary(uniqueKeysWithValues: runs.map { ($0.variant, $0) })
        let hardened = try #require(byVariant[.hardened])
        let withoutValidation = try #require(byVariant[.hardenedWithoutLibraryValidation])
        let control = try #require(byVariant[.notHardened])
        let vendor = try #require(byVariant[.vendorFramework])
        try facts.note("libraryValidationMustBeDisabled", !hardened.selfTestPassed && withoutValidation.selfTestPassed)
        try facts.finish()

        // Assert
        #expect(control.selfTestPassed && control.loadedTheLibrary, "the control without the hardened runtime: \(control)")
        #expect(hardened.selfTestPassed && !hardened.loadedTheLibrary, "the hardened executable: \(hardened)")
        #expect(withoutValidation.selfTestPassed && !withoutValidation.loadedTheLibrary, "with library validation off: \(withoutValidation)")
        #expect(!vendor.selfTestPassed && vendor.standardError.contains("different Team IDs"), "the vendored framework: \(vendor)")
    }
}

/// The scratch bundles of AA-P5's main-executable leg and their runs.
enum MainExecutableProbe {
    /// How one scratch bundle is signed.
    enum Variant: String, CaseIterable, Encodable {
        /// The re-signed framework and an app without the hardened runtime: the control that sees a library load.
        case notHardened
        /// The production signature, made by `bundle.sh sign`.
        case hardened
        /// The production signature plus `com.apple.security.cs.disable-library-validation`.
        case hardenedWithoutLibraryValidation
        /// The framework as vendored (ad hoc, no Team ID) under a hardened app: the control that sees library
        /// validation refuse.
        case vendorFramework
    }

    /// One assembled scratch bundle.
    struct Assembled {
        /// Its signature.
        let variant: Variant
        /// The `.app` folder.
        let app: URL

        /// The suite report the self-test writes.
        private var report: URL {
            app.deletingLastPathComponent().appending(path: "report.jsonl")
        }

        /// The file the inserted library creates when it loads.
        private var marker: URL {
            app.deletingLastPathComponent().appending(path: "loaded")
        }

        /// The bundle's `Fabric --self-test webrtc` with `library` inserted, its marker, its report, its data root and its
        /// keychain run in the bundle's own folder, so the four variants run at once; without a data root and keychain
        /// run of its own a test copy refuses to start (`SuiteIsolation`).
        func launch(inserting library: URL) -> Processes.Launch {
            Processes.Launch(
                executable: app.appending(path: "Contents/MacOS/Fabric"), arguments: ["--self-test", "webrtc"],
                environment: [
                    "DYLD_INSERT_LIBRARIES": library.path(percentEncoded: false), "FABRIC_PROBE_MARKER": marker.path(percentEncoded: false),
                    "FABRIC_APP_REPORT": report.path(percentEncoded: false),
                    "FABRIC_DATA_ROOT": app.deletingLastPathComponent().appending(path: "root").path(percentEncoded: false),
                    "FABRIC_KEYCHAIN_RUN": "hardening-\(variant)",
                ])
        }

        /// What the launch of `launch(inserting:)` did, read from its outcome, its report and its marker.
        func run(from outcome: ProcessOutcome) -> Run {
            let lines = (try? String(contentsOf: report, encoding: .utf8)) ?? ""
            let passed = outcome.status == 0 && lines.contains(#""event":"selfTest""#) && lines.contains(#""outcome":"passed""#)
            return Run(
                variant: variant, status: outcome.status, selfTestPassed: passed,
                loadedTheLibrary: FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)),
                standardError: String(outcome.standardError.suffix(2_000)))
        }

        /// Unregisters the bundle from LaunchServices, which may have seen it start, and deletes it.
        func remove() {
            _ = try? Processes.run(ScratchBundle.launchServicesRegister, arguments: ["-u", app.path(percentEncoded: false)])
            try? FileManager.default.removeItem(at: app)
        }
    }

    /// What one run observed.
    struct Run: Encodable, CustomStringConvertible {
        /// The signature.
        let variant: Variant
        /// The exit status.
        let status: Int32
        /// Whether the self-test exited 0 and reported `passed`.
        let selfTestPassed: Bool
        /// Whether the inserted library's constructor ran.
        let loadedTheLibrary: Bool
        /// The end of standard error, where dyld names a refused image.
        let standardError: String

        /// The run as the failure message shows it.
        var description: String {
            "status \(status), self-test passed \(selfTestPassed), library loaded \(loadedTheLibrary): \(standardError)"
        }
    }

    /// The identifier of every bundle of this leg, a suffixed variant of the scratch identifier, so the runner's
    /// sweep of LaunchServices finds a copy a killed run left.
    static let identifier = "\(ScratchBundle.identifier).hardening"

    /// The entitlements the production app is signed with.
    private static let entitlements = Repository.root.appending(path: "Packaging/Fabric.entitlements")

    /// A library whose constructor creates the file `FABRIC_PROBE_MARKER` names.
    static func insertLibrary(in folder: URL) throws(PlatformCheckError) -> URL {
        let source = folder.appending(path: "insert.c")
        let library = folder.appending(path: "insert.dylib")
        let code = """
            #include <stdio.h>
            #include <stdlib.h>
            __attribute__((constructor)) static void hit(void) {
                const char *path = getenv("FABRIC_PROBE_MARKER");
                FILE *file = path ? fopen(path, "w") : NULL;
                if (file) fclose(file);
            }

            """
        do {
            try code.write(to: source, atomically: true, encoding: .utf8)
        } catch {
            throw .fileFailed("cannot write \(source.path()): \(error)")
        }
        try Processes.tool("/usr/bin/clang", ["-dynamiclib", source.path(percentEncoded: false), "-o", library.path(percentEncoded: false)])
        return library
    }

    /// Assembles and signs the bundle of `variant` in `folder` with the platform `identity`.
    static func assemble(_ variant: Variant, in folder: URL, identity: String) throws(PlatformCheckError) -> Assembled {
        let app = folder.appending(path: "\(variant.rawValue)/Fabric.app", directoryHint: .isDirectory)
        let executable = app.appending(path: "Contents/MacOS/Fabric")
        let framework = app.appending(path: "Contents/Frameworks/WebRTC.framework", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: framework.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Repository.buildProducts.appending(path: "Fabric"), to: executable)
        } catch {
            throw .fileFailed("cannot lay out \(app.path()): \(error)")
        }
        try Processes.tool("/usr/bin/ditto", [Skeleton.webRTCSlice.appending(path: "WebRTC.framework").path(percentEncoded: false), framework.path(percentEncoded: false)])
        try writeInfoPlist(of: app)
        let path = app.path(percentEncoded: false)
        let options = ["--force", "--sign", identity, "--identifier", identifier, "--timestamp=none"]
        let hardening = ["--options", "runtime"]
        switch variant {
        case .notHardened:
            try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none", framework.path(percentEncoded: false)])
            try Processes.tool("/usr/bin/codesign", options + [path])
        case .hardened:
            let signed = try Processes.script("bundle.sh", ["sign", path])
            guard signed.status == 0 else {
                throw .processFailed("bundle.sh sign \(path) exited \(signed.status): \(signed.standardError)")
            }
        case .hardenedWithoutLibraryValidation:
            let widened = try widenedEntitlements(in: folder)
            try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none", framework.path(percentEncoded: false)])
            try Processes.tool("/usr/bin/codesign", options + hardening + ["--entitlements", widened.path(percentEncoded: false), path])
        case .vendorFramework:
            // `codesign` refuses to seal a bundle around an unsigned framework, so the app is signed around a re-signed
            // copy that the vendored one then replaces: dyld checks each image's own signature, never the seal.
            try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none", framework.path(percentEncoded: false)])
            try Processes.tool("/usr/bin/codesign", options + hardening + ["--entitlements", entitlements.path(percentEncoded: false), path])
            do {
                try FileManager.default.removeItem(at: framework)
            } catch {
                throw .fileFailed("cannot remove \(framework.path()): \(error)")
            }
            try Processes.tool("/usr/bin/ditto", [Skeleton.webRTCSlice.appending(path: "WebRTC.framework").path(percentEncoded: false), framework.path(percentEncoded: false)])
        }
        return Assembled(variant: variant, app: app)
    }

    /// A suite bundle's `Info.plist`: the identifier, the executable and `FabricTestSuite`, without which the app role
    /// ignores `--self-test` (backbone 1.4.1).
    private static func writeInfoPlist(of app: URL) throws(PlatformCheckError) {
        let plist: [String: String] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "Fabric", "CFBundlePackageType": "APPL", "CFBundleName": "Fabric",
            "FabricTestSuite": "platform",
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: app.appending(path: "Contents/Info.plist"))
        } catch {
            throw .fileFailed("cannot write the Info.plist of \(app.path()): \(error)")
        }
    }

    /// The production entitlements with `com.apple.security.cs.disable-library-validation` added.
    private static func widenedEntitlements(in folder: URL) throws(PlatformCheckError) -> URL {
        let url = folder.appending(path: "widened.entitlements")
        try? FileManager.default.removeItem(at: url)
        do {
            try FileManager.default.copyItem(at: entitlements, to: url)
        } catch {
            throw .fileFailed("cannot copy \(entitlements.path()): \(error)")
        }
        try Processes.tool("/usr/bin/plutil", ["-replace", #"com\.apple\.security\.cs\.disable-library-validation"#, "-bool", "true", url.path(percentEncoded: false)])
        return url
    }
}
