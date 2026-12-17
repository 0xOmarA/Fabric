import FabricTestScratchTesting
import Foundation
import Testing

/// The kept design renders (`scripts/design-renders.sh`, `scripts/test.sh design --keep-renders`): the review list
/// (`scripts/design-review-renders.txt`) names suites that are in shards and the screens the owner's look is judged on;
/// `scripts/design-render-index.py` lists every picture of a run folder with its screen, size and appearance, and fails,
/// naming the screen, when a review screen has no picture in light or in dark; the runner takes `--shard` more than once
/// and `--keep-renders` only for `design`.
@Suite(.scratchDirectory)
struct DesignRenderIndexTests {
    /// The index script, run in the system's Python, isolated and without writing bytecode.
    static func index(_ arguments: [String]) async throws -> ProcessResult {
        try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", Tooling.script("design-render-index.py").path(percentEncoded: false)] + arguments)
    }

    /// A PNG header of `width` x `height` pixels (all the index reads of a picture) at `path`, with the render's sidecar
    /// beside it when `sidecar` holds its key.
    static func picture(_ path: URL, width: UInt32, height: UInt32, sidecar: String? = nil) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
        for value in [width, height] {
            bytes += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }
        try Data(bytes).write(to: path)
        if let sidecar {
            try Data(sidecar.utf8).write(to: path.deletingPathExtension().appendingPathExtension("json"))
        }
    }

    /// A sidecar's key for `state` in `appearance` at `width` x `height` points.
    static func key(_ state: String, _ appearance: String, _ width: Int, _ height: Int) -> String {
        #"{"render":{"surface":"s4","state":"\#(state)","appearance":"\#(appearance)","contrast":"standard","size":{"width":\#(width),"height":\#(height)}}}"#
    }

    /// The index lists each picture with its screen, its state, its size in points and pixels and its appearance (a
    /// picture without a sidecar taking its state's one appearance), and passes when every review screen has a light and a dark
    /// picture; with a screen's dark picture taken out, it fails and names that screen and the appearance it lacks.
    @Test func indexListsEachPictureAndFailsOnAScreenWithoutDark() async throws {
        let run = try Tooling.makeScratchDirectory().appending(path: "run", directoryHint: .isDirectory)
        try Self.picture(run.appending(path: "s4/narrowest.light.standard.760x480.png"), width: 1520, height: 960, sidecar: Self.key("narrowest", "light", 760, 480))
        try Self.picture(run.appending(path: "s4/narrowest.dark.standard.760x480.png"), width: 1520, height: 960, sidecar: Self.key("narrowest", "dark", 760, 480))
        try Self.picture(run.appending(path: "s4/other.light.standard.1440x900.png"), width: 2880, height: 1800, sidecar: Self.key("other", "light", 1440, 900))
        try Self.picture(run.appending(path: "s4/other.png"), width: 4000, height: 1800)
        try Self.picture(run.appending(path: "s4/narrowest.mask.dark.png"), width: 1520, height: 2)
        let screens = run.deletingLastPathComponent().appending(path: "screens.txt")
        try Data("suite SidebarRenders\nscreen s4/narrowest.* The narrowest list pane\n".utf8).write(to: screens)

        let passed = try await Self.index([run.path(percentEncoded: false), "--screens", screens.path(percentEncoded: false)])
        let index = try String(contentsOf: run.appending(path: "index.md"), encoding: .utf8)
        try FileManager.default.removeItem(at: run.appending(path: "s4/narrowest.dark.standard.760x480.png"))
        let failed = try await Self.index([run.path(percentEncoded: false), "--screens", screens.path(percentEncoded: false)])

        #expect(passed.status == 0, "\(passed.standardError)")
        #expect(index.contains("| [s4/narrowest.dark.standard.760x480.png](s4/narrowest.dark.standard.760x480.png) | The narrowest list pane | narrowest | render | 760 x 480 pt, 1520 x 960 px | dark |"), "\(index)")
        #expect(index.contains("| [s4/other.png](s4/other.png) | s4 | other | render | 4000 x 1800 px | light |"), "\(index)")
        #expect(index.contains("None: every review screen has a picture in light and in dark."), "\(index)")
        #expect(index.contains("## Diagnostic images"))
        #expect(index.contains("| diagnostic | 1520 x 2 px | dark |"))
        #expect(failed.status == 1)
        #expect(failed.standardError.contains("missing: The narrowest list pane: no picture in dark"), "\(failed.standardError)")
    }

    /// The folder's name for a commit is its short hash, with `-modified` when tracked files differ from it.
    @Test func runNameIsTheShortHashAndSaysWhenTheTreeDiffers() async throws {
        let repository = try Tooling.makeScratchDirectory().appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        let git = URL(filePath: "/usr/bin/git")
        let path = repository.path(percentEncoded: false)
        for arguments in [
            ["init", "-q", path], ["-C", path, "-c", "user.name=T", "-c", "user.email=t@example.org", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "one"],
        ] {
            let result = try await Tooling.run(git, arguments: arguments)
            try #require(result.status == 0, "\(result.standardError)")
        }
        let short = try await Tooling.run(git, arguments: ["-C", path, "rev-parse", "--short", "HEAD"]).standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)

        let clean = try await Self.index(["--run-name", path])
        try Data("a\n".utf8).write(to: repository.appending(path: "file"))
        _ = try await Tooling.run(git, arguments: ["-C", path, "add", "file"])
        let modified = try await Self.index(["--run-name", path])

        #expect(clean.standardOutput == "\(short)\n", "\(clean.standardError)")
        #expect(modified.standardOutput == "\(short)-modified\n", "\(modified.standardError)")
    }
}
