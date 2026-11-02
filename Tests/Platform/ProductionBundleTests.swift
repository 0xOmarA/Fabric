import AppKit
import FabricTestScratchTesting
import Foundation
import Testing

/// The real production bundle (PLAN W11.1): `bundle.sh` assembles `Fabric.app` with the one executable and signs it only
/// with the Apple Development identity, so a production build that is not Apple-signed is refused at every step; and
/// the bundle's icon is present and renders (carried over from the wave-0 checks).
///
/// The checks assemble the release channel's bundle into the test's scratch folder (`ProductionBundle`) and never launch
/// or register it. The identity checks read the owner's login keychain without a prompt (the key's access list allows
/// `codesign`), and nothing here writes it.
@Suite(.scratchDirectory, .serialized)
struct ProductionBundleTests {
    /// A production build is refused unless Apple-signed: ad-hoc signing and an identity `find-identity -v` does not
    /// list (a self-signed certificate is never listed) are refused before anything is built, and a production bundle
    /// re-signed ad hoc fails `verify` and cannot be re-signed ad hoc through `sign`; the bundle `bundle.sh` signs carries
    /// a designated requirement with Apple's anchor and no `cdhash`. Weaker oracle: no self-signed identity is created in
    /// the owner's keychain, so the self-signed case is the unlisted fingerprint it reduces to.
    @Test func bundleRefusesNonAppleSignedProductionBuild() throws {
        // Arrange
        let refusedOutput = try Repository.scratchFolder(named: "refused-output")
        let unlisted = try Self.identityPlist(naming: String(repeating: "1", count: 40))
        let signedOutput = try Repository.scratchFolder(named: "signed-output")
        let copyFolder = try Repository.scratchFolder(named: "adhoc-copy")

        // Act
        let adHocAssembly = try ProductionBundle.assemble(into: refusedOutput, extra: ["--sign", "adhoc"])
        let unlistedAssembly = try ProductionBundle.assemble(into: refusedOutput, extra: ["--identity-plist", unlisted.path()])
        let signed = try ProductionBundle.assemble(into: signedOutput)
        let requirement = try ProductionBundle.designatedRequirement(of: signed.app)
        let copy = copyFolder.appending(path: "Fabric.app", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: signed.app, to: copy)
        try Processes.tool("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", copy.path(percentEncoded: false)])
        let adHocVerify = try Processes.script("bundle.sh", ["verify", copy.path(percentEncoded: false)])
        let adHocSign = try Processes.script("bundle.sh", ["sign", copy.path(percentEncoded: false), "--sign", "adhoc"])

        // Assert
        #expect(adHocAssembly.outcome.status == 1)
        #expect(adHocAssembly.outcome.standardError.contains("ad-hoc signing is refused outside --test-bundle"))
        #expect(unlistedAssembly.outcome.status == 1)
        #expect(unlistedAssembly.outcome.standardError.contains("is not a valid code-signing identity"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: refusedOutput.path()).isEmpty)
        #expect(signed.outcome.status == 0)
        #expect(requirement.contains("identifier \"app.fabric.mac\" and anchor apple generic"))
        #expect(!requirement.contains("cdhash"))
        #expect(adHocVerify.status == 1)
        #expect(adHocVerify.standardError.contains("contains a cdhash"))
        #expect(adHocSign.status == 1)
        #expect(adHocSign.standardError.contains("ad-hoc signing is refused outside --test-bundle"))
    }

    /// The assembled bundle carries the icon actool compiled from `Packaging/AppIcon.icon` (ES 1.12 step 4,
    /// CR-W14-32): `Resources/Assets.car` whose `AppIcon` has image stacks for the default (Aqua) and the dark
    /// appearance, `Info.plist` naming it in `CFBundleIconName` and `CFBundleIconFile`, and the static
    /// `Resources/AppIcon.icns` fallback with every size from 16 to 1024 pixels, which renders: drawn at 64 points it is
    /// mostly opaque, has many colours, and matches the checked-in flat export drawn inside the macOS icon grid's content
    /// box (824 of 1024 pixels, 100 from each edge). The icon the bundle resolves by name draws that same icon; on macOS
    /// 27 the name resolves through the asset catalogue's image stack (5 representations) before the icns (10), so the
    /// check compares what each draws, not their representation counts (W14.16, the PROC-W1210 follow-up). The same
    /// catalogue carries DESIGN.md 2.8's custom symbols, which the bundle resolves by name, so FabricUI's
    /// `SymbolCatalogue` finds them in the main bundle, and `AccentColor`, which `NSAccentColorName` names (2.6.7;
    /// CR-W14-55).
    @Test func productionBundleIconIsPresentAndRenders() throws {
        // Arrange
        let output = try Repository.scratchFolder(named: "icon-output")
        let assembled = try ProductionBundle.assemble(into: output)
        let resources = assembled.app.appending(path: "Contents/Resources")
        let icns = resources.appending(path: "AppIcon.icns")
        let master = try #require(NSImage(contentsOf: Repository.root.appending(path: "Packaging/AppIcon-1024.png")))
        let plist = assembled.app.appending(path: "Contents/Info.plist")

        // Act
        let iconName = try Repository.plistString("CFBundleIconName", in: plist)
        let iconFile = try Repository.plistString("CFBundleIconFile", in: plist)
        let catalog = try Processes.tool("/usr/bin/xcrun", ["assetutil", "--info", resources.appending(path: "Assets.car").path(percentEncoded: false)])
        let entries = try #require(try JSONSerialization.jsonObject(with: Data(catalog.standardOutput.utf8)) as? [[String: Any]])
        let stacks = Set(entries.filter { $0["Name"] as? String == "AppIcon" && $0["AssetType"] as? String == "IconImageStack" }
            .compactMap { $0["Appearance"] as? String })
        let icon = try #require(NSImage(contentsOf: icns))
        let byName = try #require(Bundle(url: assembled.app)?.image(forResource: iconFile))
        let sizes = Set(icon.representations.map(\.pixelsWide))
        let rendered = try IconRendering(image: icon, side: 64)
        let renderedByName = try IconRendering(image: byName, side: 64)
        let reference = try IconRendering(image: master, side: 64, inset: 100.0 / 1024.0)
        let bundle = try #require(Bundle(url: assembled.app))
        let symbols = ["fabric.face.smiling", "fabric.face.smiling.badge.plus", "fabric.shield.dotted", "fabric.slash.square"]
        let unresolved = symbols.filter { NSImage(symbolName: $0, bundle: bundle, variableValue: 1) == nil }
        let accentName = try Repository.plistString("NSAccentColorName", in: plist)
        let accent = NSColor(named: accentName, bundle: bundle)

        // Assert
        #expect(assembled.outcome.status == 0)
        #expect(iconName == "AppIcon")
        #expect(iconFile == "AppIcon")
        #expect(stacks.isSuperset(of: ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"]))
        #expect(sizes.isSuperset(of: [16, 32, 64, 128, 256, 512, 1024]))
        #expect(!byName.representations.isEmpty)
        #expect(renderedByName.meanDifference(from: reference) < 0.05)
        #expect(rendered.opaqueFraction > 0.5)
        #expect(rendered.distinctColours > 16)
        #expect(rendered.meanDifference(from: reference) < 0.05)
        #expect(unresolved.isEmpty, "\(unresolved)")
        #expect(accentName == "AccentColor")
        #expect(accent != nil)
    }

    /// A copy of `Identity.plist` whose `SigningIdentity` is `fingerprint`.
    private static func identityPlist(naming fingerprint: String) throws -> URL {
        let url = try Repository.scratchFolder(named: "identity-plist").appending(path: "Identity.plist")
        try FileManager.default.copyItem(at: Repository.identityPlist, to: url)
        try Processes.tool("/usr/bin/plutil", ["-replace", "SigningIdentity", "-string", fingerprint, url.path()])
        return url
    }
}

/// An image drawn into a square RGBA bitmap, for comparing what an icon looks like.
struct IconRendering {
    /// The bitmap's side in pixels (twice the points on a 2x backing).
    let side: Int
    /// The pixels, four bytes each (RGBA).
    let pixels: [UInt8]

    /// Draws `image` at `side` × `side` points, `inset` of the side in from each edge, and reads the pixels back.
    init(image: NSImage, side: Int, inset: CGFloat = 0) throws {
        let drawn = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            image.draw(in: rect.insetBy(dx: rect.width * inset, dy: rect.height * inset), from: .zero, operation: .copy, fraction: 1)
            return true
        }
        guard let tiff = drawn.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
            throw PlatformCheckError.fileFailed("cannot draw the icon at \(side) points")
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(bitmap.pixelsWide * bitmap.pixelsHigh * 4)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
                let channels = [colour?.redComponent, colour?.greenComponent, colour?.blueComponent, colour?.alphaComponent]
                bytes.append(contentsOf: channels.map { UInt8(clamping: Int((($0 ?? 0) * 255).rounded())) })
            }
        }
        self.side = bitmap.pixelsWide
        pixels = bytes
    }

    /// The share of pixels whose alpha is above half.
    var opaqueFraction: Double {
        let opaque = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 127 }.count
        return Double(opaque) / Double(side * side)
    }

    /// How many different colours the pixels have.
    var distinctColours: Int {
        Set(stride(from: 0, to: pixels.count, by: 4).map { Array(pixels[$0..<$0 + 4]) }).count
    }

    /// The mean absolute difference per channel from `other`, from 0 (equal) to 1.
    func meanDifference(from other: IconRendering) -> Double {
        let total = zip(pixels, other.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total) / Double(pixels.count * 255)
    }
}
