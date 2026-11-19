package import FabricRuntime
package import Foundation

/// The build the running bundle holds on disk now (`FabricBuildID` of its `Info.plist` as it is on disk), which the app's
/// registrar compares with its own (U-C-7).
package struct BundleInstalledBuild: InstalledBuildReading {
    /// The reader.
    private let reader: BundleBuildReader

    /// The build on disk of `bundle`.
    package init(bundle: Bundle) {
        reader = BundleBuildReader(bundle: bundle)
    }

    /// The disk's build, or `unreadable` when the file is missing, malformed or half replaced.
    package func installed() -> InstalledBuild {
        do {
            return .build(try reader.diskBuild())
        } catch {
            return .unreadable
        }
    }
}
