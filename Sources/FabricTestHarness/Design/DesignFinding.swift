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
}

/// What an audit found wrong.
package enum AuditProblem: Sendable, Equatable, CustomStringConvertible {
    /// A glass view descends from content that must never hold glass.
    case glassInContent(className: String, region: DesignRegion)
    /// A glass view sits in no allowed host.
    case glassOutsideHost(className: String)
    /// A view's class is neither the system's nor listed in DESIGN.md 2.1 or a package's registered list.
    case unlistedView(className: String)
    /// A resolved colour maps to no role of DESIGN.md 2.6 for its appearance within ΔE 1.
    case colourWithoutRole(colour: SRGBColour, nearestRole: String?, deltaE: Double)
    /// A role's light-mode value is not a system definition.
    case lightRoleNotSystem(role: String)
    /// `systemRed` is used for something other than `failure` or a destructive button.
    case redOutsideFailure(className: String)
    /// A symbol is not in DESIGN.md 2.8's table.
    case symbolNotInTable(name: String)
    /// A symbol does not exist on this Mac.
    case symbolMissing(name: String)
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

    /// The problem as text.
    package var description: String {
        switch self {
        case .glassInContent(let className, let region): "\(className) is glass inside \(region.rawValue)"
        case .glassOutsideHost(let className): "\(className) is glass outside every allowed host"
        case .unlistedView(let className): "\(className) is not a system view and not listed"
        case .colourWithoutRole(let colour, let nearest, let deltaE):
            "\(colour.hex) maps to no role (nearest \(nearest ?? "none"), ΔE \(Self.rounded(deltaE)))"
        case .lightRoleNotSystem(let role): "\(role)'s light value is not a system definition"
        case .redOutsideFailure(let className): "systemRed in \(className), which is neither failure nor destructive"
        case .symbolNotInTable(let name): "symbol \(name) is not in DESIGN.md 2.8"
        case .symbolMissing(let name): "symbol \(name) does not exist on this Mac"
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
