package import FabricJSON
package import Foundation

/// Builds the vision critic's packet for one surface (DESIGN.md 5.6): its renders and sidecars from a run folder,
/// the set R pairs, the captures the reference mapping names, the captures never to imitate, the spec sections, the
/// render artefacts of 5.4, the exclusion list of 1.4, the rubric and the audits' findings, written as
/// `<run>/critic/<surface>/packet.json`.
///
/// Privacy, binding: the packet refers to Slack's captures where they are (`.build/design-refs/slack/<area>/` of the
/// main checkout, never committed) and never copies one, so no capture enters the repository or a render folder. A
/// reference library inside the repository's tracked tree or inside the render run is refused, and so is a capture
/// path that leaves the library.
package enum CriticPacketBuilder {
    /// Writes the packet `request` describes and returns it.
    package static func build(_ request: CriticPacketRequest) throws(CriticPacketFailure) -> CriticPacket {
        let library = request.references
        try DesignPaths.requireOutsideTrackedTree(library.root, repository: request.repository)
        guard !DesignPaths.isInside(library.root, request.run.url) else {
            throw .referencesInsideRenderRun(library.root.path)
        }
        let renders = try renderEntries(of: request.surface, in: request.run)
        var captures: [PacketCapture] = []
        for subject in request.subjects {
            for reference in ReferenceMapping.captures(for: subject) where !captures.contains(where: { $0.id == reference.id }) {
                captures.append(PacketCapture(id: reference.id, mode: reference.mode, location: try library.location(of: reference.id)))
            }
        }
        let neverImitated = try ReferenceMapping.neverImitated.map { id throws(CriticPacketFailure) in
            PacketCapture(id: id, mode: .structureOnly, location: try library.location(of: id))
        }
        let pairs = renders.filter { $0.set == .r }.compactMap { render in
            let mode: CaptureMode = render.key.appearance == .dark ? .dark : .light
            return (captures.first { $0.mode == mode } ?? captures.first).map { ReferencePair(render: render.png, capture: $0.id) }
        }
        let packet = CriticPacket(
            surface: request.surface, subjects: request.subjects, renders: renders, referencePairs: pairs, captures: captures,
            neverImitated: neverImitated, specSections: request.specSections, findings: request.findings,
            basis: request.subjects.allSatisfy { ReferenceMapping.withoutCapture.contains($0) } ? .specOnly : .captures)
        let folder = request.run.url.appending(path: "critic", directoryHint: .isDirectory).appending(path: request.surface, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(packet.jsonValue().encoded()).write(to: folder.appending(path: "packet.json", directoryHint: .notDirectory), options: .atomic)
        } catch {
            throw .write(folder.path, "\(error)")
        }
        return packet
    }

    /// The renders of `surface` in `run`: each PNG with the sidecar beside it, in file name order. A comparison picture
    /// with a Slack capture (`<state>[.<appearance>].side-by-side.png`, a capture's crop `<state>.reference.png`) is no
    /// render and has no sidecar: a run folder shared by several suites (`scripts/design-renders.sh`, `scripts/test.sh
    /// design --keep-renders`) holds other suites' comparisons beside a surface's renders.
    private static func renderEntries(of surface: String, in run: RenderRunFolder) throws(CriticPacketFailure) -> [PacketRender] {
        let folder = run.url.appending(path: surface, directoryHint: .isDirectory)
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { name in
                name.hasSuffix(".png") && !name.hasSuffix(".side-by-side.png") && !name.hasSuffix(".reference.png")
            }.sorted()
        } catch {
            throw .noRenders(folder.path)
        }
        guard !names.isEmpty else {
            throw .noRenders(folder.path)
        }
        return try names.map { name throws(CriticPacketFailure) in
            let png = folder.appending(path: name, directoryHint: .notDirectory)
            let sidecarURL = png.deletingPathExtension().appendingPathExtension("json")
            let sidecar: RenderSidecar
            do {
                let bytes = try Data(contentsOf: sidecarURL)
                sidecar = try RenderSidecar(json: JSONDocument.parse(Array(bytes)).root)
            } catch {
                throw .unreadableSidecar(sidecarURL.path, "\(error)")
            }
            return PacketRender(key: sidecar.render, set: sidecar.set, png: png, sidecar: sidecarURL, media: sidecar.media)
        }
    }
}

/// What a packet is built from.
package struct CriticPacketRequest: Sendable {
    /// The surface the packet judges (`s3`), whose renders are in `<run>/<surface>/`.
    package let surface: String
    /// The surface and the components it uses, whose captures the mapping names (`s3`, `c16`).
    package let subjects: [String]
    /// The sections of DESIGN.md the critic reads (`DESIGN.md 3.3`, `DESIGN.md 2.11 C16`).
    package let specSections: [String]
    /// The run folder holding the renders.
    package let run: RenderRunFolder
    /// Slack's captures.
    package let references: ReferenceLibrary
    /// The repository root, whose tracked tree no capture may enter.
    package let repository: URL
    /// The audits' findings for the surface's renders.
    package let findings: [DesignFinding]

    /// A request from its parts.
    package init(
        surface: String, subjects: [String], specSections: [String], run: RenderRunFolder, references: ReferenceLibrary, repository: URL,
        findings: [DesignFinding]
    ) {
        self.surface = surface
        self.subjects = subjects
        self.specSections = specSections
        self.run = run
        self.references = references
        self.repository = repository
        self.findings = findings
    }
}

/// Slack's reference captures (DESIGN.md 5.6): a folder of areas (`messages/`, `sidebar/`), each holding its captures as
/// `<NNN>-<name>.<png|jpg>`, named `area/NNN`.
package struct ReferenceLibrary: Sendable, Equatable {
    /// The library's folder (`.build/design-refs/slack` of the main checkout).
    package let root: URL
    /// Each capture's file, by `area/NNN`, as found on this Mac.
    package let files: [String: URL]

    /// The library at `root`; a folder that is missing or holds no captures gives an empty library, since captures are
    /// optional on any Mac but the owner's (DESIGN.md 5.7).
    package static func open(_ root: URL) -> ReferenceLibrary {
        let manager = FileManager.default
        var files: [String: URL] = [:]
        for area in ((try? manager.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where !area.hasPrefix(".") {
            let folder = root.appending(path: area, directoryHint: .isDirectory)
            for name in ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
                let lower = name.lowercased()
                guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg"),
                    let number = name.split(separator: "-", maxSplits: 1).first, number.count == 3, number.allSatisfy(\.isNumber)
                else {
                    continue
                }
                files["\(area)/\(number)"] = files["\(area)/\(number)"] ?? folder.appending(path: name, directoryHint: .notDirectory)
            }
        }
        return ReferenceLibrary(root: root, files: files)
    }

    /// The default library: `FABRIC_DESIGN_REFS` when set, else `.build/design-refs/slack` of the main checkout that
    /// `repository` belongs to (a worktree's `.git` file names it).
    package static func defaultRoot(repository: URL, environment: [String: String]) -> URL {
        if let named = environment["FABRIC_DESIGN_REFS"], !named.isEmpty {
            return URL(filePath: named, directoryHint: .isDirectory)
        }
        return DesignPaths.mainCheckout(of: repository).appending(path: ".build/design-refs/slack", directoryHint: .isDirectory)
    }

    /// Where capture `id` is, checked to lie inside the library.
    func location(of id: String) throws(CriticPacketFailure) -> CaptureLocation {
        guard let file = files[id] else {
            return .unavailable
        }
        guard DesignPaths.isInside(file, root) else {
            throw .captureOutsideLibrary(id, file.path)
        }
        return .inPlace(file)
    }

    /// A library from its parts.
    init(root: URL, files: [String: URL]) {
        self.root = root
        self.files = files
    }
}

/// A packet as written.
package struct CriticPacket: Sendable, Equatable {
    /// The surface.
    package let surface: String
    /// The surface and its components.
    package let subjects: [String]
    /// Its renders.
    package let renders: [PacketRender]
    /// Set R renders with the capture each is compared with.
    package let referencePairs: [ReferencePair]
    /// The captures the mapping names, primary first.
    package let captures: [PacketCapture]
    /// The captures of excluded features.
    package let neverImitated: [PacketCapture]
    /// The spec sections to read.
    package let specSections: [String]
    /// The audits' findings.
    package let findings: [DesignFinding]
    /// What the surface is judged against.
    package let basis: JudgementBasis

    /// Every capture path the packet names.
    package var capturePaths: [URL] {
        (captures + neverImitated).compactMap { capture in
            if case .inPlace(let url) = capture.location { url } else { nil }
        }
    }
}

/// What a surface is judged against (DESIGN.md 5.6).
package enum JudgementBasis: String, Sendable, Equatable {
    /// The mapped captures, with the spec.
    case captures
    /// The spec, LANG and the HIG only: blockers only for structure, wrong components, glass misuse, red misuse and
    /// illegible text.
    case specOnly = "spec-only"
}

/// One render in a packet.
package struct PacketRender: Sendable, Equatable {
    /// Its key.
    package let key: RenderKey
    /// The set that asked for it.
    package let set: RenderSet
    /// The PNG.
    package let png: URL
    /// The sidecar.
    package let sidecar: URL
    /// Whether its media had loaded.
    package let media: MediaReadiness
}

/// A set R render and the capture beside it.
package struct ReferencePair: Sendable, Equatable {
    /// The render's PNG.
    package let render: URL
    /// The capture's name, `area/NNN`.
    package let capture: String
}

/// One capture in a packet.
package struct PacketCapture: Sendable, Equatable {
    /// Its name, `area/NNN`.
    package let id: String
    /// The renders it judges, or that only its layout counts.
    package let mode: CaptureMode
    /// Where it is.
    package let location: CaptureLocation
}

/// Where a capture is.
package enum CaptureLocation: Sendable, Equatable {
    /// In the references folder, at this path, referenced in place.
    case inPlace(URL)
    /// Not on this Mac.
    case unavailable
}

/// Why a packet could not be built.
package enum CriticPacketFailure: Error, Sendable, Equatable {
    /// The reference library lies inside the repository's tracked tree, where a capture could be committed.
    case referencesInsideRepository(String)
    /// The reference library lies inside the render run, where renders and captures would mix.
    case referencesInsideRenderRun(String)
    /// A capture's file resolves outside the library.
    case captureOutsideLibrary(String, String)
    /// The surface's folder holds no render.
    case noRenders(String)
    /// A render's sidecar could not be read.
    case unreadableSidecar(String, String)
    /// The packet could not be written.
    case write(String, String)
}

/// Path rules shared by the packet builder and the render runner.
package enum DesignPaths {
    /// Whether `url` lies inside `folder` (or is it), after resolving symbolic links of both.
    package static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Fails when `url` lies inside `repository` anywhere but its git-ignored build folder `.build`, the only part
    /// of the repository where reference captures may be (DESIGN.md 5.6, 5.7).
    package static func requireOutsideTrackedTree(_ url: URL, repository: URL) throws(CriticPacketFailure) {
        guard isInside(url, repository) else {
            return
        }
        guard isInside(url, repository.appending(path: ".build", directoryHint: .isDirectory)) else {
            throw .referencesInsideRepository(url.path)
        }
    }

    /// The main checkout of `repository`: itself, or for a worktree (whose `.git` is a file naming
    /// `<main>/.git/worktrees/<name>`) the folder holding that `.git`.
    package static func mainCheckout(of repository: URL) -> URL {
        let marker = repository.appending(path: ".git", directoryHint: .notDirectory)
        guard let text = try? String(contentsOf: marker, encoding: .utf8), text.hasPrefix("gitdir:") else {
            return repository
        }
        let gitdir = text.dropFirst("gitdir:".utf8.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let worktreeGit = URL(filePath: gitdir, directoryHint: .isDirectory)
        // <main>/.git/worktrees/<name> → <main>
        return worktreeGit.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}

/// Packets in JSON, the file the critic reads.
extension CriticPacket: JSONEncodable {
    /// Writes the packet.
    package func jsonValue() -> JSONValue {
        [
            "surface": .string(surface), "subjects": DesignJSON.array(subjects),
            "privacy": .string(
                "The Slack captures come from public articles and help pages, and some show real people. Use them only for look, layout and colour; never quote, transcribe, summarise or describe the text, names, photos or people in a capture; cite a capture as area/NNN and a region in the capture's own pixel grid. Captures are referenced in place and never copied."
            ),
            "renders": .array(
                renders.map { render in
                    [
                        "key": render.key.jsonValue(), "set": .string(render.set.rawValue), "png": .string(render.png.path),
                        "sidecar": .string(render.sidecar.path), "media": .string(render.media.rawValue),
                    ]
                }),
            "referencePairs": .array(referencePairs.map { ["render": .string($0.render.path), "capture": .string($0.capture)] }),
            "captures": .array(captures.map(Self.capture)), "neverImitated": .array(neverImitated.map(Self.capture)),
            "basis": .string(basis.rawValue), "spec": DesignJSON.array(specSections),
            "sections": ["DESIGN.md 2.12", "DESIGN.md 5.4 (render artefacts)", "DESIGN.md 1.4 (exclusions)", "DESIGN.md 5.6 (rubric)"],
            "artefacts": DesignJSON.array(RenderArtefacts.list), "exclusions": DesignJSON.array(Array(Set(ExcludedFeature.list.map(\.feature))).sorted()),
            "colourNeverTakenFrom": DesignJSON.array(ReferenceMapping.colourNeverTakenFrom),
            "rubric": DesignJSON.array((1...22).map { "G\($0)" }), "findings": DesignJSON.array(findings),
        ]
    }

    /// One capture's JSON.
    private static func capture(_ capture: PacketCapture) -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("id", .string(capture.id)), DesignJSON.member("mode", .string(capture.mode.rawValue)),
            DesignJSON.member(
                "path",
                {
                    switch capture.location {
                    case .inPlace(let url): .string(url.path)
                    case .unavailable: .null
                    }
                }()),
        ])
    }
}

/// The known render artefacts of DESIGN.md 5.4, which the critic is told and never fails a render for.
package enum RenderArtefacts {
    /// One line per artefact.
    package static let list: [String] = [
        "Glass draws as the system's opaque fallback (near-black about #1C1C1C in dark, near-white about #FBFBFB in light, with a hairline); the critic pass emulates it in two steps from the backdrop rendered without glass, each platter blurred inside its own rect, tinted, rimmed and shadowed, with its content drawn again on top. Toolbar platters take the dark look in both modes. Never judge translucency, refraction, tint strength or vibrancy from it.",
        "A tinted control (Send, a bar's forward action, the in-call item, End) is painted with its bezel role at the primary prominence; a push button tinted through bezelColor is painted as a capsule in the role's colour with its title in onPrimary.",
        "No vibrancy on glass: label roles inside glass are drawn opaque.",
        "Soft and automatic scroll edges are forced hard and the scroll pocket decoration is hidden; ScrollEdgeAudit reads the live style.",
        "No forced high-contrast appearance offscreen: Fabric's roles take their increased-contrast values from the display options; system colours and controls draw their standard values (GlassScreenCheck item 6 checks them on screen).",
        "The window draws square corners; the critic pass clips them to the 20 pt corner of the compact toolbar.",
        "An offscreen app is never active: outside set I the critic pass paints the traffic lights as an active window shows them and brings toolbar symbols to full strength; checkboxes and switches stay in the inactive style.",
        "Metal draws nothing: call renders show a still image where video goes.",
        "Open menus are not rendered; popover contents, menu-style panels and the reaction picker render as their content views beside the window render.",
        "Plain labels lose their fast-path text subviews before caching, so translucent roles composite once.",
        "Font smoothing is off, as layer-backed text on screen has none.",
        "The app icon renders flat from its PNG with a painted rim and sheen.",
        "SwiftUI forms render, but their accessibility tree is empty in process (lint ES4 and ES-S7 cover them).",
        "Card layer shadows in cacheDisplay are an open probe (R9): a light render's missing card shadow is not a finding; cardsCarryTheirSeparation checks the shadow, rim and highlight from the sidecar.",
        "Not artefacts: the field, the list frost and the selected list row are Fabric's own drawing and render exactly.",
    ]
}
