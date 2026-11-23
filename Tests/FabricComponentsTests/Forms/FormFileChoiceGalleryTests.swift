import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Choosing a long file keeps the import form's labels and button inside the 520 pt sheet.
@MainActor
struct FormFileChoiceGalleryTests {
    /// A 150-character name is cut in the middle inside the body; the label above it does not move.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aLongFilenameStaysInsideTheSheet(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/settings-sheet-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let filename = "Fabric-message-keys-\(String(repeating: "planning-notes-", count: 8))export.txt"
        let states: [(name: String, filename: String?)] = [("choose", nil), ("short", "keys.txt"), ("long", filename)]
        var placements: [String: [Part: CGRect]] = [:]
        var sizes: [CGSize] = []

        // Act
        for state in states {
            let frames = Frames()
            let host = NSHostingView(rootView: Sample(filename: state.filename, frames: frames))
            let size = host.fittingSize
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appending(path: "file-choice-\(state.name)-\(appearance).png"))
            placements[state.name] = frames.parts
            sizes.append(size)
        }

        // Assert
        let label = try #require(placements["choose"]?[.label])
        let long = try #require(placements["long"])
        let longButton = try #require(long[.button])
        let longLabel = try #require(long[.label])
        let shortButton = try #require(placements["short"]?[.button])
        #expect(sizes.allSatisfy { $0 == sizes[0] && $0.width == SheetShellSize.standard.width })
        #expect(longLabel == label)
        #expect(longButton.minX == label.minX)
        #expect(longButton.maxX <= SheetShellSize.standard.width - label.minX)
        #expect(shortButton.width < longButton.width / 2)
    }

    /// The measured parts of the sample.
    enum Part: Hashable {
        /// The File label above the button.
        case label
        /// The file button.
        case button
    }

    /// Where each part was laid out, in the sheet's coordinates.
    @MainActor final class Frames {
        /// The last frame of each part.
        var parts: [Part: CGRect] = [:]
    }

    /// Collects the frames the parts report.
    fileprivate struct PartFrames: PreferenceKey {
        /// No part measured yet.
        static let defaultValue: [Part: CGRect] = [:]

        /// Keeps every part's frame.
        static func reduce(value: inout [Part: CGRect], nextValue: () -> [Part: CGRect]) {
            value.merge(nextValue()) { $1 }
        }
    }

    /// A bordered style with the Settings button's measure.
    private struct FileButtonStyle: ButtonStyle {
        /// The label in a stroked capsule of the Settings button's height.
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.lineLimit(1)
                .padding(.horizontal, SettingsButtonGeometry.textPadding)
                .frame(height: SettingsButtonGeometry.textHeight)
                .background {
                    RoundedRectangle(cornerRadius: SettingsButtonGeometry.text.radius).stroke(Color(nsColor: .separatorColor))
                }
        }
    }

    /// The import sheet with its file and passphrase rows.
    private struct Sample: View {
        /// The chosen file, if any.
        let filename: String?
        /// Where the frames go.
        let frames: Frames

        /// Shows the full measured layout.
        var body: some View {
            SheetShell("Import Message Keys", size: .standard, surface: Color(nsColor: .windowBackgroundColor)) {
                Text("Import Message Keys").font(.title2.bold())
            } close: {
                Button("×") {}.frame(width: 28, height: 28)
            } content: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("File").fontWeight(.semibold).measured(.label)
                    FormFileChoice(filename: filename, prompt: "Choose File…", style: FileButtonStyle()) {}.measured(.button)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Passphrase").fontWeight(.semibold)
                    SecureField("", text: .constant("")).textFieldStyle(.roundedBorder)
                }
            } footer: {
                Button("Cancel") {}
                Button("Import") {}
            }
            .coordinateSpace(.named(Sample.space))
            .onPreferenceChange(PartFrames.self) { parts in
                MainActor.assumeIsolated { frames.parts = parts }
            }
        }

        /// The sheet's coordinate space.
        static let space = "sheet"
    }
}

/// Reports a view's frame in the sample sheet.
extension View {
    /// This view's frame, as `part`.
    fileprivate func measured(_ part: FormFileChoiceGalleryTests.Part) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: FormFileChoiceGalleryTests.PartFrames.self, value: [part: proxy.frame(in: .named("sheet"))])
            }
        }
    }
}
