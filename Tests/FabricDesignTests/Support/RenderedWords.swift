import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Vision

/// The words a render draws, read from its pixels (DESIGN.md 5.4 step 7): what a SwiftUI form, whose views leave no text
/// runs in a sidecar and build no accessibility elements offscreen, says in the picture itself. Vision's text
/// recognition reads the critic pass's PNG at its 2x scale, on the CPU with language correction off, so the same pixels
/// always give the same words; a phrase is found in them by its letters and digits alone, so a line break, a curly
/// apostrophe or a dropped full stop in the reading cannot hide it.
enum RenderedWords {
    /// The lines of text recognized in the PNG at `url`, top to bottom.
    static func lines(in url: URL) async throws(RenderedWordsFailure) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw .unreadable(url.path)
        }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = [Locale.Language(identifier: "en-US")]
        let cpu = request.supportedComputeStageDevices[.main]?.first { device in
            if case .cpu = device { true } else { false }
        }
        guard let cpu else {
            throw .noProcessor
        }
        request.setComputeDevice(cpu, for: .main)
        do {
            return try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }
        } catch {
            throw .recognition("\(error)")
        }
    }

    /// Whether `phrase` is among `lines`, compared by letters and digits alone, case-folded, across line ends.
    static func contains(_ phrase: String, in lines: [String]) -> Bool {
        let wanted = letters(of: phrase)
        return !wanted.isEmpty && letters(of: lines.joined(separator: " ")).contains(wanted)
    }

    /// How many times `phrase` is among `lines`, compared the same way: a phrase a form draws twice (a room's topic
    /// and the button under it) is told apart from one it draws once.
    static func occurrences(of phrase: String, in lines: [String]) -> Int {
        let wanted = letters(of: phrase)
        guard !wanted.isEmpty else {
            return 0
        }
        return letters(of: lines.joined(separator: " ")).components(separatedBy: wanted).count - 1
    }

    /// The letters and digits of `text`, lower-cased, everything else dropped.
    static func letters(of text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// Why a render's words could not be read.
enum RenderedWordsFailure: Error, Equatable {
    /// The PNG could not be decoded.
    case unreadable(String)
    /// Vision offers no CPU device for text recognition on this Mac.
    case noProcessor
    /// The recognition failed.
    case recognition(String)
}
