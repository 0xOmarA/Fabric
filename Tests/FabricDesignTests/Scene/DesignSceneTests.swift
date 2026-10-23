import AppKit
import CoreGraphics
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `DesignScene` (DESIGN.md 5.2, 5.4): the production app role over FabricNet's real transport to tuwunel, signed in
/// through the sign-in form, rendering its own window offscreen. These checks hold for today's window and every
/// window wave 14 builds: renders are sRGB, no window is ever on screen, a render of real data is not blank, and a run
/// stops every process it started.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DesignSceneTests {
    /// Today's main window, signed in to tuwunel and showing the DM with Alice that a nio peer and Fabric's own sends
    /// made, renders as a real picture: dozens of colours (a blank or one-colour render has one or two), less than 95
    /// percent of it one flat fill, the transcript's own area drawn with its messages, and the conversation's name among
    /// the text or accessibility labels drawn.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func renderOfTodaysWindowIsNotBlank() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "todays-window")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await scene.seedCorpus([.aliceDirect])
            let room = try #require(manifest.rooms[.aliceDirect])
            try await scene.waitForCorpus(manifest, rows: [.aliceDirect], timeout: .seconds(300)) { expectation in
                if case .verified = expectation { false } else { true }
            }
            session.show(room, anchor: .liveEnd, thread: .main)
            return try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: "alice-direct", appearance: .dark)), into: folder)
        }

        // Assert
        let picture = PixelSummary(run.value.pixels)
        let transcript = try #require(run.value.sidecar.views.first { $0.className == "FabricUI.TimelineTableView" })
        let messages = PixelSummary(run.value.pixels, in: transcript.frame)
        #expect(picture.distinctColours > 64, "\(picture)")
        #expect(picture.shareOfMostCommonColour < 0.95, "\(picture)")
        #expect(messages.distinctColours > 16, "\(messages)")
        #expect(messages.shareOfMostCommonColour < 0.98, "\(messages)")
        let drawn = run.value.sidecar.views.flatMap { view in view.textRuns.map(\.text) + [view.accessibility?.label].compactMap(\.self) }
        #expect(drawn.contains { $0.contains(CorpusPerson.alice.displayName) }, "\(drawn)")
    }

    /// The dark-mode text bug in today's transcript: plain message text is drawn in the drawing context's colour, which
    /// the message view never sets, so it comes out black on the dark transcript. The sampler reads that ink from the
    /// pixels and flags the messages; the same transcript in light mode, where black is legible, is not flagged.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func contrastSamplerFlagsTheDarkModeTextBugInTodaysTranscript() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "text-bug")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await scene.seedCorpus([.aliceDirect])
            let room = try #require(manifest.rooms[.aliceDirect])
            try await scene.waitForCorpus(manifest, rows: [.aliceDirect], timeout: .seconds(300)) { expectation in
                if case .verified = expectation { false } else { true }
            }
            session.show(room, anchor: .liveEnd, thread: .main)
            var outputs: [RenderOutput] = []
            for appearance in [DesignAppearance.dark, .light] {
                outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s8", state: "text-bug", appearance: appearance)), into: folder))
            }
            return outputs
        }

        // Assert
        let flagged = run.value.map { output in
            ContrastSampler.findings(in: output.sidecar, pixels: output.pixels).compactMap { finding -> String? in
                if case .lowContrast(let text, _, _, _, _) = finding.problem { text } else { nil }
            }
        }
        #expect(flagged.first?.contains("See you tomorrow then") == true, "\(flagged)")
        #expect(flagged.last?.contains("See you tomorrow then") == false, "\(flagged)")
    }

    /// Renders are tagged sRGB and their pixels are sRGB values (a swatch of `systemBlue` reads as AppKit's own sRGB
    /// conversion of it, not as the display's numbers), and from launch to quit no window of the process is on screen
    /// or visible, the production window included.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func rendersAreSRGBAndWindowsNeverShow() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "srgb")
        let watch = ScreenWatch()
        let swatchWindow = FixtureWindows.make()
        let content = try #require(swatchWindow.contentView)
        content.addSubview(FixtureWindows.swatch(frame: content.bounds, colour: .systemBlue))
        let expected = try #require(RenderAuditTests.srgb(.systemBlue, in: .aqua))

        // Act
        let run = try await DesignScene.run { scene in
            watch.look()
            _ = try await scene.signIn()
            watch.look()
            let window = try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: "signed-in", appearance: .light)), into: folder)
            watch.look()
            let swatch = try WindowRenderer.render(swatchWindow, RenderRequest(key: try RenderKey(surface: "fixture", state: "system-blue", appearance: .light)), into: folder)
            watch.look()
            return [window, swatch]
        }
        watch.look()

        // Assert
        #expect(run.value.allSatisfy { PNGPixels.isSRGB($0.png) })
        let centre = try #require(run.value.last?.pixels.colour(x: 1100, y: 720))
        #expect(centre.deltaE(to: expected) < 0.6, "\(centre.hex) against \(expected.hex)")
        #expect(watch.onScreen.isEmpty, "\(watch.onScreen)")
        #expect(watch.visible.isEmpty, "\(watch.visible)")
        #expect(watch.looks >= 5)
    }

    /// Corpus row 19's "notifications not authorized": a scene composed with a denied presenter shows the notifications
    /// banner, read by the app's own authorization monitor into the health board and selected by the window.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func deniedPresenterSceneShowsTheNotificationsBanner() async throws {
        // Arrange
        let expected = BannerSelection.banner(.delivery(.notificationsNotAuthorized(.denied)))

        // Act
        let shown = try await HealthScene.notificationsDenied()

        // Assert
        #expect(shown == expected)
    }

    /// Corpus row 19's "disk full": a scene whose data root is on a disk image shows the storage banner once the disk
    /// fills while sync brings messages in, from the store's own failed writes.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func diskImageSceneShowsTheStorageBannerOnceItsDiskFills() async throws {
        // Arrange
        let expected = BannerSelection.banner(.storage(.unavailable(.full)))

        // Act
        let shown = try await HealthScene.diskFull()

        // Assert
        #expect(shown == expected)
    }

    /// Two disk-image scenes in one process: the second signs in, because the first detached its image only after
    /// its app closed every store on it. A store left open on the detached image keeps SQLite's per-process locks on
    /// the device and inode numbers the second image gets again, and the second account's store fails with `busy`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func diskImageSceneSignsInAfterAnEarlierDiskImageSceneOfTheProcess() async throws {
        // Arrange
        let first = try await DesignScene.run(storage: .diskImage) { scene in
            try await scene.signIn().surface.account.key
        }

        // Act
        let second = try await DesignScene.run(storage: .diskImage) { scene in
            try await scene.signIn().surface.account.key
        }

        // Assert
        #expect(second.value != first.value)
    }

    /// The standard scene (quiet presenter, data root on the Mac's disk) shows neither of row 19's banners once it is
    /// renderable, so the two checks above tell the composed state apart from the scene's normal one.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func standardSceneShowsNeitherHealthTierOfRowNineteen() async throws {
        // Arrange
        let tiers = [HealthScene.notificationsDeniedBanner, HealthScene.diskFullBanner].map(BannerSelection.banner)

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            try await scene.waitForRenderable()
            return session.health.selection
        }

        // Assert
        #expect(!tiers.contains(run.value), "\(run.value)")
    }

    /// A render run starts tuwunel, the fault proxy and a nio peer, and when it ends, every one of them has stopped.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func renderRunStopsEveryProcessItStarted() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "processes")

        // Act
        let run = try await DesignScene.run { scene in
            _ = try await scene.signIn()
            _ = try await scene.seedCorpus([.weekendClimbing])
            return try await scene.render(RenderRequest(key: try RenderKey(surface: "s3", state: "after-corpus", appearance: .dark)), into: folder)
        }

        // Assert
        let names = run.processes.map(\.name)
        #expect(names.contains("tuwunel"))
        #expect(names.contains("fault proxy"))
        #expect(names.contains { $0.hasPrefix("nio ") })
        #expect(run.processes.filter(\.isRunning).isEmpty, "\(run.processes.filter(\.isRunning))")
    }

    /// A run whose body fails after its peers started still stops every process, and the failure reaches the caller.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func renderRunStopsEveryProcessItStartedWhenTheBodyFails() async throws {
        // Arrange
        let seen = ProcessesBox()

        // Act
        let outcome = await Result {
            try await DesignScene.run { scene in
                _ = try await scene.signIn()
                _ = try await scene.seedCorpus([.weekendClimbing])
                seen.processes = scene.processes
                throw DesignSceneFailure.noWindow
            }
        }

        // Assert
        #expect(outcome.isFailure)
        #expect(seen.processes.contains { $0.name.hasPrefix("nio ") })
        #expect(seen.processes.filter(\.isRunning).isEmpty, "\(seen.processes.filter(\.isRunning))")
    }
}

/// The processes a failing body saw, kept outside the run.
@MainActor
final class ProcessesBox {
    /// The processes.
    var processes: [StartedProcess] = []
}

/// What a render's pixels look like as a whole.
struct PixelSummary: CustomStringConvertible {
    /// The number of distinct colours, at 5 bits per channel.
    let distinctColours: Int
    /// The share of pixels that have the most common colour.
    let shareOfMostCommonColour: Double

    /// The summary of `pixels` inside `region` (the whole render by default), sampled every fourth pixel.
    init(_ pixels: RenderPixels, in region: DesignRect? = nil) {
        var counts: [Int: Int] = [:]
        var sampled = 0
        let area = region ?? DesignRect(x: 0, y: 0, width: Double(pixels.width / pixels.scale), height: Double(pixels.height / pixels.scale))
        let scale = Double(pixels.scale)
        let top = max(0, Int(area.y * scale))
        let bottom = min(pixels.height, Int(area.maxY * scale))
        let left = max(0, Int(area.x * scale))
        let right = min(pixels.width, Int(area.maxX * scale))
        for y in stride(from: top, to: bottom, by: 2) {
            for x in stride(from: left, to: right, by: 2) {
                guard let colour = pixels.colour(x: x, y: y) else {
                    continue
                }
                let key = (Int(colour.red * 31) << 10) | (Int(colour.green * 31) << 5) | Int(colour.blue * 31)
                counts[key, default: 0] += 1
                sampled += 1
            }
        }
        distinctColours = counts.count
        shareOfMostCommonColour = sampled == 0 ? 1 : Double(counts.values.max() ?? 0) / Double(sampled)
    }

    /// The summary as text.
    var description: String {
        "\(distinctColours) colours, \((shareOfMostCommonColour * 100).rounded())% the most common"
    }
}

/// Watches whether any window of this process is on screen: by the window server's list of on-screen windows (which
/// needs no permission and shows no prompt; window names are withheld, owners are not) and by AppKit's own
/// `isVisible`, each time the test looks.
@MainActor
final class ScreenWatch {
    /// The on-screen windows seen, as their numbers.
    private(set) var onScreen: [Int] = []
    /// The visible windows seen, as their titles.
    private(set) var visible: [String] = []
    /// How often the watch looked.
    private(set) var looks = 0

    /// Looks once.
    func look() {
        looks += 1
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        onScreen += listed.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }.compactMap { $0[kCGWindowNumber as String] as? Int }
        visible += NSApplication.shared.windows.filter(\.isVisible).map { "\(type(of: $0)) \($0.title)" }
    }
}

/// Where a test's renders go: under `FABRIC_DESIGN_RENDERS` when `scripts/design-renders.sh` set it (the folder the
/// critic reads), else in the test's scratch folder.
enum DesignRenders {
    /// The run folder for renders of `name`.
    static func folder(named name: String) throws -> RenderRunFolder {
        if let root = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"], !root.isEmpty {
            return RenderRunFolder(url: URL(filePath: root, directoryHint: .isDirectory))
        }
        return RenderRunFolder(url: try TestScratch.newFolder(named: "renders-\(name)"))
    }
}
