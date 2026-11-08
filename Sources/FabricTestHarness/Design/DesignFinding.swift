package import FabricJSON

/// One thing an audit of DESIGN.md 5.5 found wrong in a render: which audit, which render and view, and what is wrong
/// in data, so a test asserts the exact finding and the critic packet lists it.
package struct DesignFinding: Sendable, Equatable, CustomStringConvertible {
    /// The audit that found it.
    package let audit: DesignAuditName
    /// The render it was found in.
    package let render: RenderKey
    /// The sidecar index of the view, or `nil` for a finding about a menu or a layer outside the view tree.
    package let view: Int?
    /// What is wrong.
    package let problem: AuditProblem

    /// A finding from its parts.
    package init(audit: DesignAuditName, render: RenderKey, view: Int?, problem: AuditProblem) {
        self.audit = audit
        self.render = render
        self.view = view
        self.problem = problem
    }

    /// The finding as one line, for test failures and logs.
    package var description: String {
        "\(audit.rawValue) \(render.surface)/\(render.fileName)\(view.map { " view \($0)" } ?? ""): \(problem)"
    }
}

/// The audits of DESIGN.md 5.5 that run over renders.
package enum DesignAuditName: String, Sendable, Equatable, CaseIterable {
    /// `GlassAudit`.
    case glass = "GlassAudit"
    /// `CustomViewAudit`.
    case customView = "CustomViewAudit"
    /// `ColourAudit`.
    case colour = "ColourAudit"
    /// `SymbolAudit`.
    case symbol = "SymbolAudit"
    /// `FeatureAudit`.
    case feature = "FeatureAudit"
    /// `ContrastSampler`.
    case contrast = "ContrastSampler"
    /// `MotionRecorder`.
    case motion = "MotionRecorder"
    /// `KeyViewLoopAudit`.
    case keyViewLoop = "KeyViewLoopAudit"
    /// ES's `AccessibilityAudit`, run over the rendered window.
    case accessibility = "AccessibilityAudit"
    /// `GlassTintAudit` (revision 3).
    case glassTint = "GlassTintAudit"
    /// `MaterialAudit` (revision 3).
    case material = "MaterialAudit"
    /// `ScrollEdgeAudit` (revision 3).
    case scrollEdge = "ScrollEdgeAudit"
    /// `cardsCarryTheirSeparation` (revision 3).
    case cardSeparation = "cardsCarryTheirSeparation"
    /// `ThemeDriftCheck` (revision 3).
    case themeDrift = "ThemeDriftCheck"
    /// The geometry check (`GeometryAudit`).
    case geometry = "GeometryAudit"
    /// `fontsAreLatoOrMonaco` over a render (`FontAudit`).
    case font = "fontsAreLatoOrMonaco"
}

/// What an audit found wrong.
package enum AuditProblem: Sendable, Equatable, CustomStringConvertible {
    /// A glass view descends from content that must never hold glass.
    case glassInContent(className: String, region: DesignRegion)
    /// A glass view sits in no allowed host.
    case glassOutsideHost(className: String)
    /// A glass view or bezel descends from another glass view (2.9.7 rule 1).
    case glassOnGlass(className: String)
    /// Glass shapes of one host do not share one container (2.9.7 rule 2).
    case glassNotInOneContainer(className: String, host: DesignRegion)
    /// A glass view holds subviews beside its `contentView` (2.9.7 rule 3).
    case glassHoldsStraySubviews(className: String, count: Int)
    /// A glass shape holds no enabled control (2.9.7 rule 10).
    case glassWithoutControl(className: String)
    /// A view names a region retired with the Messages look.
    case retiredRegion(className: String, region: DesignRegion)
    /// `NSGlassEffectView.tintColor` is set (2.9.7 rule 5).
    case glassTintColour(className: String)
    /// A tinted glass control outside 2.9.2's tint column.
    case tintOutsideTintColumn(className: String, region: DesignRegion?)
    /// A second tinted glass control in one area (2.9.7 rule 6).
    case secondTintInArea(className: String, region: DesignRegion)
    /// Send, Save or a bar's forward action tinted while the window is not key (2.9.9).
    case tintWhileNotKey(className: String)
    /// An `NSVisualEffectView` that is Fabric's subclass, not AppKit's own (2.9.5).
    case fabricMaterial(className: String)
    /// AppKit's `NSVisualEffectView` that the list wash does not cover (2.9.5).
    case uncoveredMaterial(className: String)
    /// A view under the list pane answers `allowsVibrancy = true` (2.9.5).
    case vibrancyUnderListPane(className: String)
    /// A shadow, border or filter on glass or between it and its container (2.9.7 rule 5).
    case effectOnGlass(className: String, effect: LayerEffect)
    /// A translucent layer over a whole card or window that is not `mediaDim` (2.9.7 rule 12).
    case translucentFullAreaLayer(className: String)
    /// An accessory's live scroll edge style differs from 2.9.8's table.
    case scrollEdgeStyle(accessory: String, region: DesignRegion?, found: ScrollEdgeStyle, expected: ScrollEdgeStyle?)
    /// A card lacks the separation 2.9.6 gives it in the render's appearance.
    case cardWithoutSeparation(className: String, missing: String)
    /// A sampled pixel of a theme region lies outside 2.6.13's drift limits.
    case themeDrift(region: String, colour: SRGBColour, reasons: [String])
    /// A view's class is neither the system's nor listed in DESIGN.md 2.1 or a package's registered list.
    case unlistedView(className: String)
    /// A resolved colour maps to no role of DESIGN.md 2.6 for its appearance within ΔE 1.
    case colourWithoutRole(colour: SRGBColour, nearestRole: String?, deltaE: Double)
    /// `newLine` colours a view that is not the New line (principle 5).
    case newLineOutsideTheNewLine(className: String)
    /// A theme role colours a card or a view inside one, other than the tab underline and the jump flash (principle 13).
    case themeRoleInCard(role: String, className: String)
    /// A theme role colours a view outside the frame (field, band, rail, list pane) and outside every card: a sheet, a
    /// popover, a view no region holds (principle 13).
    case themeRoleOutsideTheFrame(role: String, className: String)
    /// A theme role colours a view of the Settings window outside its Appearance examples
    /// (`settingsCarriesNoThemeColourOutsideExamples`, 3.24).
    case themeColourInSettings(role: String, className: String)
    /// A colour other than a label role, a status tint or an image inside a glass subtree (2.9.7 rule 7).
    case colourOnGlass(role: String, className: String)
    /// In dark, a card's fill resolves to a role that is not neutral (`noticeSurfacesAreNeutralInDark`).
    case notNeutralInDark(role: String, className: String)
    /// `systemRed` is used for something other than `failure` or a destructive button.
    case redOutsideFailure(className: String)
    /// A symbol is not in DESIGN.md 2.8's table.
    case symbolNotInTable(name: String)
    /// A symbol does not exist on this Mac.
    case symbolMissing(name: String)
    /// A text run is drawn in a font that is not Lato, Monaco, an emoji face or a symbol face (principle 19).
    case fontNotFabric(font: String, text: String)
    /// A retired padlock (`lock.fill`, `lock.open`, `lock.shield`, `lock.slash`, `lock.circle.dotted`) is drawn.
    case retiredPadlock(name: String)
    /// The join rule's padlock stands beside an encryption string.
    case padlockOnEncryption(name: String)
    /// An encryption or trust shield stands at a join-rule position.
    case shieldOnJoinRule(name: String)
    /// Something drawn or offered belongs to the exclusion list of DESIGN.md 1.4.
    case excludedFeature(entry: String, found: String, place: FeaturePlace)
    /// A menu item maps to no trace row of DESIGN.md 1.5.
    case menuItemWithoutTrace(menu: String, title: String)
    /// A text run or meaningful glyph has too little contrast against its sampled background (`foreground` is the
    /// declared colour over the background, or the ink read from the pixels).
    case lowContrast(text: String, ratio: Double, required: Double, foreground: SRGBColour, background: SRGBColour)
    /// A layer gained an animation other than opacity while Reduce Motion was on, or any animation while the step
    /// allows none.
    case motionUnderReduceMotion(step: String, layer: String, keyPath: String)
    /// A step expected an animation it never got (the recorder saw nothing where motion must appear).
    case motionMissing(step: String, keyPath: String)
    /// An enabled control the key-view loop never reaches.
    case unreachableByKeyboard(className: String)
    /// The key-view loop ends at this view instead of returning to where it started.
    case keyViewLoopOpen(lastClassName: String)
    /// ES's accessibility audit reported this.
    case accessibility(String)
    /// A measured frame value is off its token by more than the tolerance (`GeometryAudit`).
    case geometry(element: String, measured: Double, expected: Double)

    /// The problem as text.
    package var description: String {
        switch self {
        case .glassInContent(let className, let region): "\(className) is glass inside \(region.rawValue)"
        case .glassOutsideHost(let className): "\(className) is glass outside every allowed host"
        case .glassOnGlass(let className): "\(className) is glass on glass"
        case .glassNotInOneContainer(let className, let host): "\(className) does not share the container of the other glass in \(host.rawValue)"
        case .glassHoldsStraySubviews(let className, let count): "\(className) holds \(count) subviews beside its content view"
        case .glassWithoutControl(let className): "\(className) is glass holding no enabled control"
        case .retiredRegion(let className, let region): "\(className) names the retired region \(region.rawValue)"
        case .glassTintColour(let className): "\(className) sets tintColor on glass"
        case .tintOutsideTintColumn(let className, let region): "\(className) is tinted glass in \(region?.rawValue ?? "no region"), outside the tint column"
        case .secondTintInArea(let className, let region): "\(className) is a second tinted glass control in \(region.rawValue)"
        case .tintWhileNotKey(let className): "\(className) is tinted while the window is not key"
        case .fabricMaterial(let className): "\(className) is Fabric's own NSVisualEffectView"
        case .uncoveredMaterial(let className): "\(className) is a material the list wash does not cover"
        case .vibrancyUnderListPane(let className): "\(className) allows vibrancy under the list pane"
        case .effectOnGlass(let className, let effect): "\(className) carries \(effect.rawValue) on or around glass"
        case .translucentFullAreaLayer(let className): "\(className) is a translucent full-area layer other than mediaDim"
        case .scrollEdgeStyle(let accessory, let region, let found, let expected):
            "\(accessory) in \(region?.rawValue ?? "no region") has the \(found.rawValue) edge, expected \(expected?.rawValue ?? "an accessory 2.9.8 lists")"
        case .cardWithoutSeparation(let className, let missing): "\(className) lacks \(missing)"
        case .themeDrift(let region, let colour, let reasons): "\(region) pixel \(colour.hex) drifts by \(reasons.joined(separator: ", "))"
        case .unlistedView(let className): "\(className) is not a system view and not listed"
        case .colourWithoutRole(let colour, let nearest, let deltaE):
            "\(colour.hex) maps to no role (nearest \(nearest ?? "none"), ΔE \(Self.rounded(deltaE)))"
        case .newLineOutsideTheNewLine(let className): "newLine colours \(className), which is not the New line"
        case .themeRoleInCard(let role, let className): "theme role \(role) colours \(className) inside a card"
        case .themeRoleOutsideTheFrame(let role, let className): "theme role \(role) colours \(className) outside the frame"
        case .themeColourInSettings(let role, let className): "theme role \(role) colours \(className) in Settings outside its Appearance examples"
        case .colourOnGlass(let role, let className): "\(role) colours \(className) on glass, where only label roles and status tints go"
        case .notNeutralInDark(let role, let className): "\(role) fills \(className) in a dark card, where fills are neutral"
        case .redOutsideFailure(let className): "systemRed in \(className), which is neither failure nor destructive"
        case .symbolNotInTable(let name): "symbol \(name) is not in DESIGN.md 2.8"
        case .symbolMissing(let name): "symbol \(name) does not exist on this Mac"
        case .fontNotFabric(let font, let text): "\"\(text)\" is drawn in \(font), which is not Lato, Monaco or an emoji or symbol face"
        case .retiredPadlock(let name): "symbol \(name) is a padlock DESIGN.md 2.8 retires"
        case .padlockOnEncryption(let name): "symbol \(name) marks encryption; the padlock is for join rules only"
        case .shieldOnJoinRule(let name): "symbol \(name) marks a join rule; shields are for encryption and trust only"
        case .excludedFeature(let entry, let found, let place): "\(place.rawValue) \"\(found)\" is the excluded \(entry)"
        case .menuItemWithoutTrace(let menu, let title): "menu \(menu) item \(title) has no trace row"
        case .lowContrast(let text, let ratio, let required, let foreground, let background):
            "\"\(text.prefix(40))\" \(foreground.hex) on \(background.hex) is \(Self.rounded(ratio)):1, needs \(Self.rounded(required)):1"
        case .motionUnderReduceMotion(let step, let layer, let keyPath): "\(step): \(layer) animates \(keyPath) under Reduce Motion"
        case .motionMissing(let step, let keyPath): "\(step): no \(keyPath) animation"
        case .unreachableByKeyboard(let className): "\(className) is never reached by the key-view loop"
        case .keyViewLoopOpen(let className): "the key-view loop ends at \(className) instead of returning"
        case .accessibility(let text): text
        case .geometry(let element, let measured, let expected): "\(element) is \(measured) pt where FabricMetric gives \(expected) pt"
        }
    }

    /// `value` with two decimals, for messages.
    private static func rounded(_ value: Double) -> String {
        "\((value * 100).rounded() / 100)"
    }
}

/// Where the feature audit found an excluded item.
package enum FeaturePlace: String, Sendable, Equatable {
    /// Drawn text (a label, a button title).
    case text
    /// An accessibility label.
    case accessibilityLabel = "accessibility label"
    /// A symbol.
    case symbol
    /// A menu item.
    case menuItem = "menu item"
}

/// Findings in JSON, as the critic packet and the run's audit report list them.
extension DesignFinding: JSONEncodable {
    /// Writes the finding.
    package func jsonValue() -> JSONValue {
        DesignJSON.object([
            DesignJSON.member("audit", .string(audit.rawValue)), DesignJSON.member("render", render.jsonValue()),
            DesignJSON.member("view", ifPresent: view.map { .number(JSONNumber($0)) }), DesignJSON.member("problem", .string(problem.description)),
        ])
    }
}
