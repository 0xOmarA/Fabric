import CoreGraphics
import FabricAPI
import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestTime
import Foundation
import ImageIO

/// The production request coordinator of one account straight at a tuwunel instance, for interop tests that read
/// through `RequestSender` (the agent's `AttachmentReads`). Its clock is a manual one nobody advances: the reads take no
/// retry and wait for no timer, so nothing in them depends on real time (TESTING rule 2).
enum InteropCoordinator {
    /// Runs `body` with a coordinator for `account` on `instance` and the account key it is registered under, and stops
    /// following the network when `body` returns.
    static func with<Result: Sendable>(
        instance: TuwunelInstance, account: TestAccount, _ body: @Sendable (any RequestSender, AccountKey) async throws -> Result
    ) async throws -> Result {
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let homeserver = try HomeserverURL(validating: instance.baseURL.absoluteString)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: OneInteropAccount(account: key, homeserver: homeserver), credentials: FixedInteropToken(token: AccessToken(account.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: ManualTimeSource().timeSource, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                result = .success(try await body(coordinator, key))
            } catch {
                result = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return result
        }
        return try result.get()
    }
}

/// One account at one homeserver.
private struct OneInteropAccount: AccountEndpoints {
    /// The account.
    let account: AccountKey
    /// Its homeserver.
    let homeserver: HomeserverURL

    /// The homeserver of the account.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        account == self.account ? .found(homeserver) : .notRegistered
    }
}

/// A token that never changes.
private struct FixedInteropToken: CredentialSource {
    /// The token.
    let token: AccessToken

    /// The token at the initial generation.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(token, .initial, .member)
    }

    /// No refresh exists here.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .softLoggedOut
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }
}

/// A photo with GPS metadata, made with ImageIO from a generated bitmap so no binary fixture is checked in, and the
/// reads a test checks a received copy with.
enum GeotaggedPhoto {
    /// A JPEG of `width` × `height` carrying the GPS position given.
    static func jpeg(width: Int, height: Int, latitude: Double, longitude: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(bitmap(width: width, height: height) as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E",
            ]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// Whether `data` holds a GPS dictionary.
    static func hasLocation(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return false
        }
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    /// The width and height ImageIO reads in `data`, as text (none when it reads no image).
    static func pixelSize(of data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return "none"
        }
        return "\(width)x\(height)"
    }

    /// An uncompressed 24-bit BMP of `width` × `height` in bands of colour.
    private static func bitmap(width: Int, height: Int) -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        var data = Data(
            Array("BM".utf8) + littleEndian(54 + rowBytes * height) + littleEndian(0) + littleEndian(54) + littleEndian(40) + littleEndian(width)
                + littleEndian(height) + [1, 0, 24, 0] + littleEndian(0) + littleEndian(rowBytes * height) + littleEndian(2_835)
                + littleEndian(2_835) + littleEndian(0) + littleEndian(0))
        for line in 0..<height {
            let level = UInt8(truncatingIfNeeded: line * 255 / max(height, 1))
            var row = Data(repeating: level, count: width * 3)
            row.append(Data(count: rowBytes - width * 3))
            data.append(row)
        }
        return data
    }

    /// Four little-endian bytes of `value`.
    private static func littleEndian(_ value: Int) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
}
