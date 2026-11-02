package import FabricCore
package import FabricNotify
package import Foundation

/// Reads the bundle's `FabricBuildID` (PN 1.2.2): 16 random bytes `scripts/bundle.sh` writes into `Info.plist` as
/// 32 lower-case hex digits for every assembly. It is the registration stamp (PN 1.2.3), `added_build` of every add
/// (PN 1.8.2) and the update detector (PN 1.4).
///
/// The running build comes from the bundle's loaded info dictionary (`object(forInfoDictionaryKey:)`), which keeps
/// the values of the launch; the disk build decodes `Contents/Info.plist` from disk with `PropertyListDecoder` at each
/// call, so an update installed in place since the launch reads as a different build. `diskChanges(time:)` watches that
/// file, so the old agent notices an update without waiting for its safety pass (PN 1.4).
///
/// ```swift
/// let reader = BundleBuildReader()
/// let running = try reader.runningBuild()
/// if try reader.diskBuild() != running { yieldAndExit() }
/// ```
package struct BundleBuildReader: Sendable {
    /// The key `bundle.sh` writes.
    package static let key = "FabricBuildID"

    /// The bundle of the running process (or a test's bundle folder).
    private let bundle: Bundle

    /// A reader of `bundle` (the running bundle by default).
    package init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    /// The build of the running process, as loaded at launch.
    package func runningBuild() throws(BuildReadError) -> BuildStamp {
        guard let value = bundle.object(forInfoDictionaryKey: Self.key) else {
            throw .absent
        }
        guard let text = value as? String else {
            throw .malformed
        }
        return try Self.stamp(of: text)
    }

    /// The build of the bundle on disk now.
    package func diskBuild() throws(BuildReadError) -> BuildStamp {
        let data: Data
        do {
            data = try Data(contentsOf: infoPlist)
        } catch {
            throw .unreadable
        }
        let decoded: InfoPlistBuild
        do {
            decoded = try PropertyListDecoder().decode(InfoPlistBuild.self, from: data)
        } catch {
            throw .malformed
        }
        guard let text = decoded.build else {
            throw .absent
        }
        return try Self.stamp(of: text)
    }

    /// A stream that yields each time the bundle's `Info.plist` on disk changes, is replaced or reappears, until
    /// the stream ends (`InfoPlistWatch`); a missing file is looked for on the continuous clock of `time`.
    package func diskChanges(time: TimeSource) -> TrackedStream<DiskBuildChange> {
        InfoPlistWatch.stream(file: infoPlist, time: time)
    }

    /// `Contents/Info.plist` of the bundle.
    private var infoPlist: URL {
        bundle.bundleURL.appending(path: "Contents").appending(path: "Info.plist")
    }

    /// The stamp of 32 lower-case hex digits.
    static func stamp(of text: String) throws(BuildReadError) -> BuildStamp {
        let digits = Array(text.utf8)
        guard digits.count == 32, LowerHex.isLowerHex(text) else {
            throw .malformed
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(16)
        for index in stride(from: 0, to: digits.count, by: 2) {
            bytes.append(nibble(digits[index]) << 4 | nibble(digits[index + 1]))
        }
        return BuildStamp(bytes: bytes)
    }

    /// The value of one lower-case hex digit.
    private static func nibble(_ digit: UInt8) -> UInt8 {
        digit >= UInt8(ascii: "a") ? digit - UInt8(ascii: "a") + 10 : digit - UInt8(ascii: "0")
    }
}

/// One change of the bundle on disk; the reader reads the new build.
package struct DiskBuildChange: Sendable, Equatable {
    /// A change.
    package init() {}
}

/// The part of `Info.plist` the reader decodes.
struct InfoPlistBuild: Decodable {
    /// `FabricBuildID`, absent in a bundle `bundle.sh` did not assemble.
    let build: String?

    /// The plist key.
    enum CodingKeys: String, CodingKey {
        /// `FabricBuildID`.
        case build = "FabricBuildID"
    }
}

/// Why a build could not be read.
package enum BuildReadError: Error, Sendable, Equatable {
    /// The bundle has no `FabricBuildID` (a process outside an assembled bundle, such as tests and `swift run`).
    case absent
    /// The value is not 32 lower-case hex digits, or the plist does not decode.
    case malformed
    /// `Contents/Info.plist` cannot be read from disk.
    case unreadable
}
