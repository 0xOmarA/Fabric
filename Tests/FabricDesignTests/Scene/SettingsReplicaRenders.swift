import AppKit
import CoreImage
import FabricAppRole
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// The Settings window beside Slack's Preferences, at the same scale, for the owner's bar ("identical with the
/// exception of the liquid glass and the modern look"). Each render is the window at Slack's modal height (697 pt; the
/// width stays Settings' fixed 780 pt) in the capture's appearance, written with a side-by-side PNG: the capture's
/// Preferences modal cropped out of the capture on the left, Fabric's window on the right, both at their own 2x pixels
/// and top-aligned, so a point measures the same on both sides. Slack's panes hold Slack's own options; the pairs
/// compare the pane list, the header, the sections, the rows, the type and the colours, not the options themselves.
/// The captures live outside git (DESIGN.md 5.6): a Mac without them gets the renders alone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsReplicaRenders {
    /// Slack's Preferences modal height in points, which the renders take.
    static let size = DesignSize(width: 780, height: 697)

    /// Each pane with a Slack counterpart, light and dark where the gallery has both.
    @Test(arguments: SettingsReplica.all)
    func settingsBesideSlacksPreferences(_ replica: SettingsReplica) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-replica")

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            await SettingsRenders.answerAccountReads(of: session, in: scene)
            let window = try await SettingsRenders.open(replica.pane, in: scene)
            if case .notifications = replica.pane {
                try await scene.settle("the notification pane's facts") {
                    if case .ready = session.settings.notifications { true } else { false }
                }
            }
            let key = try RenderKey(surface: "s24-replica", state: replica.state, appearance: replica.appearance, size: Self.size)
            let output = try await scene.render(RenderRequest(key: key), of: window, into: folder)
            let reference = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(replica.reference)")
            let sideBySide = output.png.deletingLastPathComponent().appending(path: "\(replica.state).side-by-side.png")
            let wrote = FileManager.default.fileExists(atPath: reference.path(percentEncoded: false))
            if wrote {
                try CroppedSideBySide.write(reference: reference, crop: replica.modal, render: output.png, to: sideBySide)
            }
            return (output, wrote ? sideBySide : nil, window.frame.width)
        }

        // Assert
        let (output, sideBySide, width) = run.value
        #expect(FileManager.default.fileExists(atPath: output.png.path(percentEncoded: false)))
        #expect(width == 780)
        if let sideBySide {
            #expect(FileManager.default.fileExists(atPath: sideBySide.path(percentEncoded: false)))
        }
    }
}

/// One Settings pane and the Slack Preferences capture it is compared with.
struct SettingsReplica: Sendable, CustomTestStringConvertible {
    /// The render's state name.
    let state: String
    /// The pane.
    let pane: SettingsPane
    /// The appearance of the capture.
    let appearance: FabricTestHarness.DesignAppearance
    /// The capture's path under `.build/design-refs/slack/` of the main checkout.
    let reference: String
    /// The Preferences modal inside the capture, in its pixels from the top left.
    let modal: CGRect

    /// The state name.
    var testDescription: String { state }

    /// The modal of the 2560 by 1506 captures (`preferences/003`, `004`, `026`, `027`).
    static let tall = CGRect(x: 480, y: 56, width: 1600, height: 1394)
    /// The modal of the 2560 by 1440 captures (`preferences/045`, `056`, `057`).
    static let short = CGRect(x: 480, y: 56, width: 1600, height: 1328)

    /// The pairs.
    static let all: [SettingsReplica] = [
        SettingsReplica(
            state: "notifications-light", pane: .notifications, appearance: .light,
            reference: "preferences/003-preferences-notifications-default-top-light.jpg", modal: tall),
        SettingsReplica(
            state: "notifications-dark", pane: .notifications, appearance: .dark,
            reference: "preferences/004-preferences-notifications-default-top-dark.jpg", modal: tall),
        SettingsReplica(
            state: "appearance-light", pane: .appearance, appearance: .light,
            reference: "preferences/026-preferences-appearance-light-system-light.jpg", modal: tall),
        SettingsReplica(
            state: "appearance-dark", pane: .appearance, appearance: .dark,
            reference: "preferences/027-preferences-appearance-dark-selected-dark.jpg", modal: tall),
        SettingsReplica(
            state: "messages-and-media-light", pane: .messagesAndMedia, appearance: .light,
            reference: "preferences/045-preferences-messages-media-inline-media-and-links-light.jpg", modal: short),
        SettingsReplica(
            state: "privacy-light", pane: .privacyAndSecurity, appearance: .light,
            reference: "preferences/057-preferences-privacy-visibility-blocked-empty-and-hidden-light.jpg", modal: short),
    ]
}

/// The side-by-side image of a crop of a capture and a render, top-aligned and 16 pixels apart on white, both at 2x so
/// lengths compare directly: a capture taken at another scale (the channel-management dialogs are at about 1.85x,
/// measured from their 22 pt titles' 29 to 30 px caps) is resampled by `scale` to 2x first.
enum CroppedSideBySide {
    /// The channel-management captures' factor to 2x: Slack's 22 pt dialog titles measure a 29 to 30 px cap there and
    /// 32 px in the Preferences captures, which are at 2x.
    static let dialogCaptureScale: CGFloat = 2 / 1.85

    /// Writes the comparison of `crop` of `reference`, resampled by `scale`, and `render` to `output` as a PNG.
    static func write(reference: URL, crop: CGRect, scale: CGFloat = 1, render: URL, to output: URL) throws {
        guard let whole = image(at: reference), let cropped = whole.cropping(to: crop), let fabric = image(at: render) else {
            throw RenderFailure.unreadable(reference.path(percentEncoded: false))
        }
        var resampled = CIImage(cgImage: cropped)
        if scale != 1, let filter = CIFilter(name: "CILanczosScaleTransform") {
            filter.setValue(resampled, forKey: kCIInputImageKey)
            filter.setValue(scale, forKey: kCIInputScaleKey)
            filter.setValue(1, forKey: kCIInputAspectRatioKey)
            resampled = filter.outputImage ?? resampled
        }
        let captureWidth = Int(resampled.extent.width.rounded())
        let captureHeight = Int(resampled.extent.height.rounded())
        let gap = 16
        let width = captureWidth + gap + fabric.width
        let height = max(captureHeight, fabric.height)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let left = resampled.transformed(by: CGAffineTransform(translationX: -resampled.extent.minX, y: CGFloat(height - captureHeight) - resampled.extent.minY))
        let right = CIImage(cgImage: fabric).transformed(
            by: CGAffineTransform(translationX: CGFloat(captureWidth + gap), y: CGFloat(height - fabric.height)))
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: canvas)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let composed = CIContext().createCGImage(right.composited(over: left.composited(over: white)), from: canvas, format: .RGBA8, colorSpace: space)
        else {
            throw RenderFailure.encoding
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw RenderFailure.encoding
        }
        CGImageDestinationAddImage(destination, composed, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw RenderFailure.write(output.path(percentEncoded: false), "the side-by-side PNG")
        }
    }

    /// The first image of the file at `url`.
    private static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
