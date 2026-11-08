import FabricJSON
import FabricTestHarness
import FabricUI
import Foundation

/// Runs every audit of DESIGN.md 5.5 that reads a render over a surface's renders and writes the findings to
/// `<run>/findings/<surface>.json` (5.4 step 7), where the critic packet and the surface packages read them: the
/// sidecar audits, the pixel audits over the plain pass, `ColourAudit` over FabricUI's palette (`ColourPalettes`),
/// `GeometryAudit` over FabricMetric's values (`GeometrySpecs`), `fontsAreLatoOrMonaco` (`FontAudit`) and the accessibility audit the renderer ran over the
/// live window (`RenderOutput.accessibility`).
@MainActor
enum DesignAudits {
    /// The findings of every render in `outputs`, written for `surface`.
    static func write(_ outputs: [RenderOutput], surface: String, context: FeatureContext, into run: RenderRunFolder) throws -> [DesignFinding] {
        let roles = CardRoles.values
        let palette = ColourPalettes.fabric
        var findings: [DesignFinding] = []
        for output in outputs {
            let sidecar = output.sidecar
            findings += GlassAudit.findings(in: sidecar)
            findings += GlassTintAudit.findings(in: sidecar)
            findings += MaterialAudit.findings(in: sidecar)
            findings += ScrollEdgeAudit.findings(in: sidecar)
            findings += CardSeparationAudit.findings(in: sidecar, roles: roles)
            findings += ThemeDriftCheck.findings(in: sidecar, pixels: output.pixels)
            findings += CustomViewAudit.findings(in: sidecar, catalog: .designSystem)
            findings += FeatureAudit.findings(in: sidecar, context: context, traces: .notChecked)
            findings += SymbolAudit.findings(in: sidecar)
            findings += SymbolAudit.padlockFindings(in: sidecar)
            findings += FontAudit.findings(in: sidecar)
            findings += KeyViewLoopAudit.findings(in: sidecar)
            findings += ContrastSampler.findings(in: sidecar, pixels: output.pixels)
            findings += ColourAudit.findings(in: sidecar, palette: palette)
            findings += GeometryAudit.findings(in: sidecar, spec: GeometrySpecs.fabric(for: sidecar))
            findings += output.accessibility
        }
        let folder = run.url.appending(path: "findings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(DesignJSON.array(findings).encoded()).write(to: folder.appending(path: "\(surface).json"), options: .atomic)
        return findings
    }
}

/// The values of 2.9.6's separation roles from FabricUI's `FabricColor`, the only owner of the tokens.
@MainActor
enum CardRoles {
    /// `cardRim`, `cardHighlight` and `cardEdge` in the four appearances.
    static var values: CardSeparationRoles {
        let variants: [(AppearanceVariant, FabricUI.DesignAppearance)] = [
            (AppearanceVariant(appearance: .light, contrast: .standard), .light), (AppearanceVariant(appearance: .dark, contrast: .standard), .dark),
            (AppearanceVariant(appearance: .light, contrast: .high), .highContrastLight), (AppearanceVariant(appearance: .dark, contrast: .high), .highContrastDark),
        ]
        func table(_ role: FabricUI.ColourRole) -> [AppearanceVariant: SRGBColour] {
            Dictionary(uniqueKeysWithValues: variants.map { variant, appearance in
                let value = FabricColor.resolved(role, in: appearance)
                return (variant, SRGBColour(red: Double(value.red), green: Double(value.green), blue: Double(value.blue), alpha: Double(value.alpha)))
            })
        }
        return CardSeparationRoles(rim: table(.cardRim), highlight: table(.cardHighlight), edge: table(.cardEdge))
    }
}
