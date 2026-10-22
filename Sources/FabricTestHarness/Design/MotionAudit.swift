/// DESIGN.md 5.5 `MotionRecorder`'s rule over what the recorder saw: with Reduce Motion on, the layers that animate
/// during send, receive, tapback, overlay open and edit gain only `opacity` animations, and typing gains none (its dots
/// hold still at 60 percent, DESIGN.md 2.10); with it off, each step's expected animations appear, so a recorder that
/// sees nothing cannot pass a surface whose motion broke.
///
/// Motion is never rendered (DESIGN.md 5.3); the AppKit side records the animations each step adds to the layers of
/// the window (`animationKeys()` with each animation's key path), and this audit judges the log.
package enum MotionAudit {
    /// The findings of `log` with Reduce Motion `reduceMotion`.
    package static func findings(in log: MotionLog, reduceMotion: DisplayFlag) -> [DesignFinding] {
        var findings: [DesignFinding] = []
        for step in log.steps {
            switch reduceMotion {
            case .on:
                for animation in step.animations where step.kind == .typing || animation.keyPath != "opacity" {
                    findings.append(
                        DesignFinding(
                            audit: .motion, render: log.render, view: nil,
                            problem: .motionUnderReduceMotion(step: step.name, layer: animation.layer, keyPath: animation.keyPath)))
                }
            case .off:
                for expected in step.expected where !step.animations.contains(where: { $0.keyPath == expected }) {
                    findings.append(DesignFinding(audit: .motion, render: log.render, view: nil, problem: .motionMissing(step: step.name, keyPath: expected)))
                }
            }
        }
        return findings
    }
}

/// What the motion recorder saw while a surface went through its animated steps.
package struct MotionLog: Sendable, Equatable {
    /// The surface and state the steps ran in.
    package let render: RenderKey
    /// The steps in order.
    package let steps: [MotionStep]

    /// A log from its parts.
    package init(render: RenderKey, steps: [MotionStep]) {
        self.render = render
        self.steps = steps
    }
}

/// One animated step (send, receive, tapback, overlay open, edit, typing) and the animations it added.
package struct MotionStep: Sendable, Equatable {
    /// The step's name, for findings (`send`).
    package let name: String
    /// Which rule the step follows under Reduce Motion.
    package let kind: MotionStepKind
    /// The key paths that must animate with Reduce Motion off (`position`, `transform`).
    package let expected: [String]
    /// The animations the recorder saw.
    package let animations: [LayerAnimation]

    /// A step from its parts.
    package init(name: String, kind: MotionStepKind, expected: [String], animations: [LayerAnimation]) {
        self.name = name
        self.kind = kind
        self.expected = expected
        self.animations = animations
    }
}

/// Which Reduce Motion rule a step follows.
package enum MotionStepKind: Sendable, Equatable {
    /// Moves, scales and springs become opacity fades.
    case moving
    /// The typing dots hold still: no animation at all.
    case typing
}

/// One animation a layer gained.
package struct LayerAnimation: Sendable, Equatable {
    /// The layer, by its name or its view's class and index (`FabricUI.BubbleView[3]`).
    package let layer: String
    /// The animation's key in the layer (`animationKeys()`).
    package let key: String
    /// The animated property (`opacity`, `position`, `transform.scale`); a group lists one entry per member, a
    /// transition `transition`.
    package let keyPath: String

    /// An animation from its parts.
    package init(layer: String, key: String, keyPath: String) {
        self.layer = layer
        self.key = key
        self.keyPath = keyPath
    }
}
