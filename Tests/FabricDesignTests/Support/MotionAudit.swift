enum MotionAudit {
    enum Problem: Sendable, Equatable {
        case motionUnderReduceMotion(step: String, layer: String, keyPath: String)
        case motionMissing(step: String, keyPath: String)
    }

    static func findings(in log: MotionLog, reduceMotion: DisplayFlag) -> [Problem] {
        var findings: [Problem] = []
        for step in log.steps {
            switch reduceMotion {
            case .on:
                for animation in step.animations where step.kind == .typing || animation.keyPath != "opacity" {
                    findings.append(.motionUnderReduceMotion(step: step.name, layer: animation.layer, keyPath: animation.keyPath))
                }
            case .off:
                for expected in step.expected where !step.animations.contains(where: { $0.keyPath == expected }) {
                    findings.append(.motionMissing(step: step.name, keyPath: expected))
                }
            }
        }
        return findings
    }
}

struct MotionLog: Sendable, Equatable {
    let render: RenderKey
    let steps: [MotionStep]
}

struct MotionStep: Sendable, Equatable {
    let name: String
    let kind: MotionStepKind
    let expected: [String]
    let animations: [LayerAnimation]
}

enum MotionStepKind: Sendable, Equatable {
    case moving
    case typing
}

struct LayerAnimation: Sendable, Equatable {
    let layer: String
    let key: String
    let keyPath: String
}
