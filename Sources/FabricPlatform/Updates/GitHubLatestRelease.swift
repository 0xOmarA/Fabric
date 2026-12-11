package import Foundation
internal import Darwin

/// Stable tags order releases. Neither release IDs nor bundle stamps have an ordering.
package struct UpdateVersion: Codable, Comparable, CustomStringConvertible, Sendable {
    let major: UInt32
    let minor: UInt32
    let patch: UInt32

    package init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let major = Self.component(parts[0]),
              let minor = Self.component(parts[1]), let patch = Self.component(parts[2]) else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    private static func component(_ text: Substring) -> UInt32? {
        guard !text.isEmpty, text.utf8.count <= 10, text.count == 1 || text.first != "0",
              text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt32(text)
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    package var description: String { "\(major).\(minor).\(patch)" }
}

package enum UpdateArchitecture: String, Codable, Sendable {
    case arm64
    case x86_64
    case universal

    /// A translated x86_64 process still selects the Apple silicon installer.
    package static var hardware: Self {
        var arm: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = unsafe sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0)
        return result == 0 && arm == 1 ? .arm64 : .x86_64
    }
}

package enum UpdateProblem: Error, Codable, Equatable, Sendable {
    case unavailable
    case network
    case rateLimited(Date)
    case invalidRelease
    case missingInstaller
    case invalidDownload
    case couldNotVerify
    case incompatible(String)
    case protectedLocation
    case moveToApplications
    case anotherCopy
    case managed
    case insufficientSpace
    case busy
    case needsRepair
}

package struct UpdateOffer: Codable, Equatable, Sendable {
    package struct Identity: Codable, Equatable, Sendable {
        package let releaseID: UInt64
        package let tag: String
        package let assetID: UInt64
        package let size: Int64
        package let digest: String
    }

    package let identity: Identity
    package let version: UpdateVersion
    package let asset: URL
    package let notes: String
    package let notesURL: URL
    package let architecture: UpdateArchitecture
}

package enum LatestUpdate: Equatable, Sendable {
    case current
    case ahead
    case available(UpdateOffer)

    var offer: UpdateOffer? {
        if case .available(let offer) = self { return offer }
        return nil
    }
}

package struct GitHubLatestRelease: Decodable, Sendable {
    package static let latestURL = URL(string: "https://api.github.com/repos/0xOmarA/Fabric/releases/latest")!
    package static let releasesURL = URL(string: "https://github.com/0xOmarA/Fabric/releases")!
    package static let stableDownloadURL = releasesURL.appending(path: "latest")
    static let maxResponseBytes = 1_048_576

    let id: UInt64
    let draft: Bool
    let prerelease: Bool
    let tag_name: String
    let body: String?
    let assets: [Asset]

    struct Asset: Decodable, Sendable {
        let id: UInt64?
        let name: String?
        let state: String?
        let size: Int64?
        let digest: String?
        let browser_download_url: URL?
    }

    package static func select(
        _ data: Data, installed: UpdateVersion, architecture: UpdateArchitecture, releases: URL = releasesURL
    ) throws -> LatestUpdate {
        guard data.count <= maxResponseBytes,
              let release = try? JSONDecoder().decode(Self.self, from: data) else { throw UpdateProblem.invalidRelease }
        return try release.select(installed: installed, architecture: architecture, releases: releases)
    }

    private func select(installed: UpdateVersion, architecture: UpdateArchitecture, releases: URL) throws -> LatestUpdate {
        guard id > 0, !draft, !prerelease, tag_name.first == "v",
              let version = UpdateVersion(String(tag_name.dropFirst())) else { throw UpdateProblem.invalidRelease }

        // Resolve the asset even for the installed version. An incomplete Latest is a failed check.
        let native = assets.filter { $0.name == Self.assetName(version, architecture) }
        let universal = assets.filter { $0.name == Self.assetName(version, .universal) }
        guard native.count <= 1, universal.count <= 1 else { throw UpdateProblem.invalidRelease }
        let choice = native.first ?? universal.first
        let selectedArchitecture = native.isEmpty ? UpdateArchitecture.universal : architecture
        let assetName = Self.assetName(version, selectedArchitecture)
        let expectedAsset = releases.appending(path: "download").appending(path: tag_name).appending(path: assetName)
        guard let asset = choice else { throw UpdateProblem.missingInstaller }
        guard let assetID = asset.id, assetID > 0, asset.state == "uploaded", let size = asset.size,
              size > 0, size <= 8 * 1_024 * 1_024 * 1_024,
              let digest = asset.digest, Self.validDigest(digest),
              asset.browser_download_url == expectedAsset else { throw UpdateProblem.invalidRelease }

        if version == installed { return .current }
        if version < installed { return .ahead }
        return .available(UpdateOffer(
            identity: .init(releaseID: id, tag: tag_name, assetID: assetID, size: size, digest: digest),
            version: version, asset: expectedAsset, notes: Self.notes(body ?? ""),
            notesURL: releases.appending(path: "tag").appending(path: tag_name),
            architecture: selectedArchitecture))
    }

    private static func assetName(_ version: UpdateVersion, _ architecture: UpdateArchitecture) -> String {
        "Fabric-\(version)-macos-\(architecture.rawValue).dmg"
    }

    private static func validDigest(_ digest: String) -> Bool {
        guard digest.hasPrefix("sha256:"), digest.utf8.count == 71 else { return false }
        return digest.utf8.dropFirst(7).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func notes(_ text: String) -> String {
        let bytes = text.utf8.prefix(4096)
        return String(data: Data(bytes), encoding: .utf8)
            ?? String(data: Data(bytes.dropLast(1)), encoding: .utf8)
            ?? String(data: Data(bytes.dropLast(2)), encoding: .utf8)
            ?? String(decoding: bytes.dropLast(3), as: UTF8.self)
    }
}
