import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers

/// A video or recording is sent without where it was made (ES 1.5.7): each fixture carries a planted position (and a
/// place) where cameras, phones and voice memos write one, goes through the preparer the composer uses, and what was
/// staged is decrypted and searched byte by byte by the test (`MovieFixtures.traces`), not by AVFoundation, which
/// exported it, nor by the app's check.
@Suite(.scratchDirectory) struct MediaLocationTests {
    /// A QuickTime video (`©xyz`, location items, a place), an MPEG-4 video (`loci`) and an `.m4a` voice memo (`loci`)
    /// are staged with no trace of the location, as the same kind of media of the same length.
    @Test(arguments: MediaLocationCase.allCases)
    func locatedMediaIsStagedWithoutItsLocation(_ sample: MediaLocationCase) async throws {
        // Arrange
        let run = try await MediaRun(sample)

        // Act
        let preparation = try await run.preparer.prepare(run.source, name: sample.fileName)

        // Assert
        #expect(!MovieFixtures.traces(in: try Data(contentsOf: run.source)).isEmpty, "the fixture must carry the planted location")
        guard case .prepared(let plan) = preparation else {
            Issue.record("expected a plan, got \(preparation)")
            return
        }
        let sent = try MediaRun.decrypt(plan.content.staged)
        #expect(MovieFixtures.traces(in: sent) == [], "\(sample) kept its location")
        #expect(plan.kind == sample.kind)
        #expect(plan.duration != .none)
        #expect(try run.stagedNames() == Set([plan.content.staged.file.url.lastPathComponent] + plan.thumbnailNames))
        #expect(try run.temporaryNames() == [], "an export was left in the temporary area")
    }

    /// A video or recording that carries no location is staged as it is, byte for byte.
    @Test(arguments: [MediaLocationCase.cleanMovie, .cleanWave])
    func mediaWithoutALocationIsStagedUnchanged(_ sample: MediaLocationCase) async throws {
        // Arrange
        let run = try await MediaRun(sample)

        // Act
        let preparation = try await run.preparer.prepare(run.source, name: sample.fileName)

        // Assert
        guard case .prepared(let plan) = preparation else {
            Issue.record("expected a plan, got \(preparation)")
            return
        }
        #expect(try MediaRun.decrypt(plan.content.staged) == (try Data(contentsOf: run.source)))
        #expect(plan.name.value == sample.fileName)
    }

    /// A video with a second track: a camera's telemetry track (GPS in GoPro's `gpmd` format, a kind AVFoundation does
    /// not even list) is sent without it, the export having dropped it and the staged file's own track table read again;
    /// a subtitle track naming the position and the place, as drones write one, and a QuickTime chapter track, whose
    /// words the check cannot judge, are refused with "can't check": nothing is staged.
    @Test(arguments: [
        TrackCase(sample: .telemetryVideo, refusal: nil),
        TrackCase(sample: .subtitledVideo, refusal: .locationNotCheckable(.video)),
        TrackCase(sample: .chapteredVideo, refusal: .locationNotCheckable(.video)),
        TrackCase(sample: .chapteredMpeg4, refusal: .locationNotCheckable(.video)),
    ])
    func videoWithAnotherKindOfTrackIsSentCleanOrRefused(_ track: TrackCase) async throws {
        // Arrange
        let run = try await MediaRun(track.sample)

        // Act
        var outcome: Result<MediaPlan, MediaPreparationFailure>
        do {
            switch try await run.preparer.prepare(run.source, name: track.sample.fileName) {
            case .prepared(let plan): outcome = .success(plan)
            case .notAudioVisual: outcome = .failure(.unreadable)
            }
        } catch {
            outcome = .failure(error)
        }

        // Assert
        #expect(!MovieFixtures.traces(in: try Data(contentsOf: run.source)).isEmpty, "the fixture must carry the planted location")
        switch (outcome, track.refusal) {
        case (.success(let plan), nil):
            let sent = try MediaRun.decrypt(plan.content.staged)
            #expect(MovieFixtures.traces(in: sent) == [], "\(track.sample) kept its location")
            #expect(MediaLocationCheck.traces(in: sent) == [])
        case (.failure(let failure), let refusal?):
            #expect(failure == refusal)
            #expect(try run.stagedNames() == [])
        default:
            Issue.record("\(track.sample): expected \(String(describing: track.refusal)), got \(outcome)")
        }
        #expect(try run.temporaryNames() == [])
    }

    /// A video holding a track of words (subtitles, chapters) is refused before any export is tried: an export would keep
    /// the words or drop them (AVFoundation's passthrough to MPEG-4 drops a chapter track, measured with an
    /// editing app's MP4 in row C3), and either changes what the person meant to send without telling them.
    @Test(arguments: [MediaLocationCase.subtitledVideo, .chapteredVideo, .chapteredMpeg4])
    func videoWithATrackOfWordsIsRefusedBeforeAnyExport(_ sample: MediaLocationCase) async throws {
        // Arrange
        let asked = Mutex(0)
        let run = try await MediaRun(sample) { video, type in
            asked.withLock { $0 += 1 }
            return LocationExport.ways(video: video, type: type)
        }

        // Act
        var failure: MediaPreparationFailure?
        do {
            _ = try await run.preparer.prepare(run.source, name: sample.fileName)
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == .locationNotCheckable(.video))
        #expect(asked.withLock { $0 } == 0, "an export was tried")
        #expect(try run.stagedNames() == [])
    }

    /// A recording whose container holds metadata the check cannot read (a WAVE `LIST` chunk) is re-encoded into an
    /// `.m4a` without it, under the same name with the new extension.
    @Test func recordingTheCheckCannotReadIsSentReencoded() async throws {
        // Arrange
        let run = try await MediaRun(.waveWithInfo)

        // Act
        let preparation = try await run.preparer.prepare(run.source, name: "memo.wav")

        // Assert
        guard case .prepared(let plan) = preparation else {
            Issue.record("expected a plan, got \(preparation)")
            return
        }
        let sent = try MediaRun.decrypt(plan.content.staged)
        #expect(sent.dropFirst(4).starts(with: Array("ftyp".utf8)))
        #expect(sent.range(of: Data("a memo".utf8)) == nil)
        #expect(plan.mimeType.essence == "audio/mp4")
        #expect(plan.name.value == "memo.m4a")
    }

    /// When no export removes the location, nothing is staged and the preparation says so: a location found is
    /// `locationNotRemovable`, metadata the check cannot read is `locationNotCheckable`, each naming what was refused.
    @Test(arguments: [
        RefusalCase(sample: .quickTimeVideo, refusal: .locationNotRemovable(.video)),
        RefusalCase(sample: .voiceMemo, refusal: .locationNotRemovable(.recording)),
        RefusalCase(sample: .waveWithInfo, refusal: .locationNotCheckable(.recording)),
    ])
    func mediaIsRefusedWhenNoExportRemovesItsLocation(_ refusal: RefusalCase) async throws {
        // Arrange
        let run = try await MediaRun(refusal.sample, exports: false)

        // Act
        var failure: MediaPreparationFailure?
        do {
            _ = try await run.preparer.prepare(run.source, name: refusal.sample.fileName)
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == refusal.refusal)
        #expect(try run.stagedNames() == [])
    }

    /// The app's check reads every planted location the test's search finds, and passes the files that carry none.
    @Test(arguments: MediaLocationCase.allCases + [.cleanMovie, .cleanWave, .waveWithInfo, .telemetryVideo, .subtitledVideo, .chapteredVideo, .chapteredMpeg4])
    func checkFindsThePlantedLocation(_ sample: MediaLocationCase) async throws {
        // Arrange
        let run = try await MediaRun(sample)
        let data = try Data(contentsOf: run.source)

        // Act
        let traces = MediaLocationCheck.traces(in: data)

        // Assert
        switch sample {
        case .cleanMovie, .cleanWave: #expect(traces.isEmpty)
        case .waveWithInfo: #expect(traces == [.unreadableMetadata(.mediaContainer)])
        case .telemetryVideo: #expect(traces.isSuperset(of: [.movieLocation, .unreadableMetadata(.movieTrack)]))
        case .subtitledVideo, .chapteredVideo, .chapteredMpeg4: #expect(traces == [.unreadableMetadata(.textTrack)])
        default: #expect(traces.contains(.movieLocation))
        }
    }
}

/// One fixture written for a preparation.
struct MediaRun {
    /// The fixture's file.
    let source: URL
    /// The staging folder.
    let staging: AccountFolder
    /// The temporary plaintext area.
    let temporary: TemporaryPlaintextArea
    /// The preparer.
    let preparer: MediaPreparer

    /// A run of `sample` whose preparer is offered the exports `ways` returns.
    init(_ sample: MediaLocationCase, ways: @escaping @Sendable (Bool, UTType?) -> [LocationExport]) async throws {
        try await self.init(sample, exports: true, ways: ways)
    }

    /// A run of `sample`; without `exports` the preparer has no way to remove a location.
    init(_ sample: MediaLocationCase, exports: Bool = true, ways: (@Sendable (Bool, UTType?) -> [LocationExport])? = nil) async throws {
        let scratch = try TestScratch.newFolder(named: "media-location")
        source = scratch.appending(path: sample.fileName)
        try await sample.write(to: source, scratch: scratch)
        staging = AccountFolder(["staging"], in: scratch.appending(path: "account"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        temporary = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 1)
        let offered: @Sendable (Bool, UTType?) -> [LocationExport]
        if let ways {
            offered = ways
        } else if exports {
            offered = { video, type in LocationExport.ways(video: video, type: type) }
        } else {
            offered = { _, _ in [] }
        }
        preparer = MediaPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded), census: .standalone(), temporary: temporary, exports: offered)
    }

    /// The files in staging.
    func stagedNames() throws -> Set<String> {
        let path = staging.url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return []
        }
        return Set(try FileManager.default.contentsOfDirectory(atPath: path))
    }

    /// The files in the temporary area.
    func temporaryNames() throws -> [String] {
        let path = temporary.directory.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return []
        }
        return try FileManager.default.contentsOfDirectory(atPath: path)
    }

    /// The plaintext of staged ciphertext.
    static func decrypt(_ staged: StagedCiphertext) throws -> Data {
        let verdict = try AttachmentCipher.decrypt(
            source: FixtureBytes(data: try Data(contentsOf: staged.file.url)), encryption: staged.encryption, into: MemoryAttachmentSink())
        guard case .hashMatches(let sink) = verdict else {
            throw StagedDecryptionFailure.hashMismatch
        }
        return Data(sink.bytes)
    }
}

extension MediaPlan {
    /// The staged thumbnail's name, if any.
    var thumbnailNames: [String] {
        guard case .staged(let staged, _) = thumbnail else {
            return []
        }
        return [staged.staged.file.url.lastPathComponent]
    }
}

/// A fixture and the refusal it must meet when no export is offered.
struct RefusalCase: Sendable, CustomTestStringConvertible {
    /// The fixture.
    let sample: MediaLocationCase
    /// The refusal.
    let refusal: MediaPreparationFailure

    var testDescription: String { "\(sample)" }
}

/// A video with a second track and what must become of it (nil: sent clean).
struct TrackCase: Sendable, CustomTestStringConvertible {
    /// The video.
    let sample: MediaLocationCase
    /// Its refusal, or nil when it must be sent without its location.
    let refusal: MediaPreparationFailure?

    var testDescription: String { "\(sample)" }
}

/// A video or recording fixture.
enum MediaLocationCase: Sendable, CaseIterable, CustomTestStringConvertible {
    /// A QuickTime movie with `©xyz`, location items and a place.
    case quickTimeVideo
    /// An MPEG-4 video with `loci`.
    case mpeg4Video
    /// An `.m4a` with `loci`, as a voice memo.
    case voiceMemo
    /// A QuickTime movie with no location.
    case cleanMovie
    /// A WAVE file with nothing but sound.
    case cleanWave
    /// A WAVE file with an INFO list.
    case waveWithInfo
    /// A QuickTime video with location items and a GoPro-style telemetry track.
    case telemetryVideo
    /// A QuickTime video whose subtitle track names the position and the place.
    case subtitledVideo
    /// A QuickTime video whose chapter track names the place.
    case chapteredVideo
    /// An MPEG-4 video whose chapter track names the place, as editing apps export one (a passthrough export to MPEG-4
    /// drops the chapter track).
    case chapteredMpeg4

    /// The cases with a planted location.
    static let allCases: [MediaLocationCase] = [.quickTimeVideo, .mpeg4Video, .voiceMemo]

    /// Its name as the user's file.
    var fileName: String {
        switch self {
        case .quickTimeVideo, .cleanMovie, .telemetryVideo, .subtitledVideo, .chapteredVideo: "clip.mov"
        case .chapteredMpeg4: "chapters.mp4"
        case .mpeg4Video: "clip.mp4"
        case .voiceMemo: "memo.m4a"
        case .cleanWave, .waveWithInfo: "memo.wav"
        }
    }

    /// What it is sent as.
    var kind: AttachmentKind {
        switch self {
        case .quickTimeVideo, .mpeg4Video, .cleanMovie, .telemetryVideo, .subtitledVideo, .chapteredVideo, .chapteredMpeg4: .video
        case .voiceMemo, .cleanWave, .waveWithInfo: .audio
        }
    }

    /// Writes the fixture at `url`.
    func write(to url: URL, scratch: URL) async throws {
        switch self {
        case .quickTimeVideo: try MovieFixtures.movie(brand: "qt  ", location: .quickTime).write(to: url)
        case .mpeg4Video: try MovieFixtures.movie(brand: "mp42", location: .loci).write(to: url)
        case .cleanMovie: try MovieFixtures.movie(brand: "qt  ", location: .none).write(to: url)
        case .telemetryVideo: try MovieFixtures.movie(brand: "qt  ", location: .quickTime, extra: .telemetry).write(to: url)
        case .subtitledVideo: try MovieFixtures.movie(brand: "qt  ", location: .none, extra: .subtitles).write(to: url)
        case .chapteredVideo: try MovieFixtures.movie(brand: "qt  ", location: .none, extra: .chapters).write(to: url)
        case .chapteredMpeg4: try MovieFixtures.movie(brand: "mp42", location: .none, extra: .chapters).write(to: url)
        case .cleanWave: try MovieFixtures.wave().write(to: url)
        case .waveWithInfo: try MovieFixtures.wave(extra: MovieFixtures.infoChunk).write(to: url)
        case .voiceMemo:
            let wave = scratch.appending(path: "source.wav")
            try MovieFixtures.wave().write(to: wave)
            try await MovieFixtures.recording(at: url, from: wave)
        }
    }

    var testDescription: String {
        switch self {
        case .quickTimeVideo: "QuickTime video"
        case .mpeg4Video: "MPEG-4 video"
        case .voiceMemo: "voice memo"
        case .cleanMovie: "movie without location"
        case .cleanWave: "WAVE"
        case .waveWithInfo: "WAVE with INFO"
        case .telemetryVideo: "video with a telemetry track"
        case .subtitledVideo: "video with subtitles"
        case .chapteredVideo: "video with chapters"
        case .chapteredMpeg4: "MPEG-4 video with chapters"
        }
    }
}
