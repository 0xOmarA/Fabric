/// DESIGN.md 5.5 `fontsAreSystemFonts` over a render (principle 19): every font a text run of the render's sidecar was
/// drawn in is SF Pro, SF Pro Rounded or SF Mono, the system's own faces, so no reference app's face (Lato, its display
/// face, an icon font) and no other family (Helvetica, Menlo) reaches a window. FabricFont's unit test checks the
/// roles' fonts; this audit checks what each render actually drew, AppKit's own controls included.
///
/// A sidecar records a run's font by its PostScript name. The system faces carry names of their own: the hidden
/// system names (`.AppleSystemUIFont`, the text styles' `.AppleSystemUIFace…`, `.SFNS-…`, `.SFNSMono-…`,
/// `.SFNSRounded-…`) and the installed SF Pro, SF Pro Rounded and SF Mono names (`SFPro-…`, `SFProRounded-…`,
/// `SFMono-…`). SF Compact, New York and every other family are refused.
package enum FontAudit {
    /// The PostScript name prefixes of SF Pro, SF Pro Rounded and SF Mono.
    package static let systemPrefixes: [String] = [
        ".AppleSystemUIFont", ".AppleSystemUIFace", ".SFNS-", ".SFNSMono", ".SFNSRounded", ".SFNSText", ".SFNSDisplay", ".SFUI-", ".SFUIText",
        ".SFUIDisplay", ".SFUIMono", ".SFMono", "SFPro-", "SFProText-", "SFProDisplay-", "SFProRounded-", "SFMono-", "SFNS-", "SFNSMono-",
        "SFNSRounded-",
    ]

    /// Whether `font`, a PostScript name, is one of the system faces.
    package static func isSystemFont(_ font: String) -> Bool {
        systemPrefixes.contains { font.hasPrefix($0) } || font == ".SFNS" || font == "SFNS"
    }

    /// One finding per text run of `sidecar`'s shown views drawn in a font that is not a system face.
    package static func findings(in sidecar: RenderSidecar) -> [DesignFinding] {
        var findings: [DesignFinding] = []
        for view in sidecar.views where view.visibility == .shown {
            for run in view.textRuns where !isSystemFont(run.font) {
                findings.append(
                    DesignFinding(audit: .font, render: sidecar.render, view: view.id, problem: .fontNotSystem(font: run.font, text: run.text)))
            }
        }
        return findings
    }
}
