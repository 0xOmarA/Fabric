package import Foundation
package import SwiftUI

/// What the ask card says (AA 4.7, DESIGN.md 3.24.13).
nonisolated package enum AgentStepsCopy {
    /// The section's title.
    package static let title = "Waiting for your approval"
    /// What the section is, under its title.
    package static let explanation = "These apps want to do something other people will see. Nothing happens until you allow it."
    /// Allow.
    package static let allow = "Allow"
    /// Don't Allow.
    package static let dontAllow = "Don't Allow"
    /// A step whose display Fabric cannot open (another Mac's key, a damaged row, an older agent's step).
    package static let unreadable = "Fabric can't show what this app is asking. Don't Allow refuses it."
    /// The line under a step: what happens without an answer.
    package static func lapses(_ date: Date, locale: Locale) -> String {
        "If you don't answer by \(AgentsCopy.time(date, locale: locale)), nothing happens."
    }
    /// The line while an answer is being written or could not be.
    package static let answerFailed = "Your answer couldn't be saved. Try again."

    /// The line after an answer to an ask that no longer waited, so nothing was done.
    package static func ended(_ ended: AgentAskEnded) -> String {
        switch ended {
        case .withdrawn: "The app withdrew that request before your answer, so nothing was done."
        case .lapsed: "That request lapsed before your answer, so nothing was done."
        case .answered: "That request was already answered."
        }
    }
}

/// Why an ask the person answered no longer waited for an answer (AA 4.7).
nonisolated package enum AgentAskEnded: Sendable, Hashable {
    /// The app withdrew it.
    case withdrawn
    /// It lapsed.
    case lapsed
    /// It was answered already.
    case answered
}

/// What became of an answer to an ask (AA 4.7).
nonisolated package enum AgentAskAnswer: Sendable, Hashable {
    /// Recorded.
    case kept
    /// Not written.
    case failed
    /// The ask no longer waited, so nothing was recorded.
    case ended(AgentAskEnded)
}

/// One ask waiting for the person (AA 4.7): which app asks, its sentence, the labelled rows (people and conversations
/// by name where Fabric knows them), the prepared command's preview (the message, the new name), and when it lapses.
nonisolated package struct AgentPendingStep: Sendable, Hashable, Identifiable {
    /// What the answer names: the terms of the step row drawn, as text (the step id first), so the answer covers that row.
    package let id: String
    /// The account the step acts on, by its key.
    package let account: String
    /// The sentence, with the app's name and the account filled in; `nil` when the display could not be opened.
    package let sentence: String?
    /// The labelled rows, then the preview's rows, each a label and a value.
    package let rows: [AgentStepLine]
    /// Fabric's line for a value whose class needs a step.
    package let stepLine: String?
    /// When the ask lapses, on the account's homeserver clock.
    package let lapses: Date?

    /// A step of its parts.
    package init(id: String, account: String, sentence: String?, rows: [AgentStepLine], stepLine: String?, lapses: Date?) {
        self.id = id
        self.account = account
        self.sentence = sentence
        self.rows = rows
        self.stepLine = stepLine
        self.lapses = lapses
    }
}

/// One labelled line of an ask.
nonisolated package struct AgentStepLine: Sendable, Hashable {
    /// The label.
    package let label: String
    /// The value, drawn as data.
    package let value: String

    /// A line of its parts.
    package init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Settings › Agents' ask card (AA 4.7): each ask with its sentence, its rows, when it lapses, and Don't Allow and Allow.
/// Allow is the only way an asked action goes ahead; the answer is recorded with its MAC and the agent acts on it.
package struct AgentStepsSection: View {
    /// The asks, oldest first.
    let steps: [AgentPendingStep]
    /// Whether the last answer could not be written.
    let failed: Bool
    /// Why the last answer did nothing, when its ask no longer waited.
    let ended: AgentAskEnded?
    /// Carries out the answers.
    let perform: (AgentsAction) -> Void
    /// The person's locale, for the times.
    @Environment(\.locale) private var locale

    /// A card of `steps`.
    package init(steps: [AgentPendingStep], failed: Bool, ended: AgentAskEnded? = nil, perform: @escaping (AgentsAction) -> Void) {
        self.steps = steps
        self.failed = failed
        self.ended = ended
        self.perform = perform
    }

    /// The card.
    package var body: some View {
        PrefsSection(AgentStepsCopy.title) {
            PrefsText(AgentStepsCopy.explanation, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.bottom, 10)
            ForEach(steps) { step in
                VStack(alignment: .leading, spacing: 4) {
                    PrefsText(step.sentence ?? AgentStepsCopy.unreadable, role: .prefsLabel, colour: .fixed(.bodyText))
                        .accessibilityLabel(step.sentence ?? AgentStepsCopy.unreadable).accessibilityAddTraits(.isHeader)
                    ForEach(Array(step.rows.enumerated()), id: \.offset) { _, line in
                        PrefsValueRow(line.label, value: line.value)
                    }
                    if let stepLine = step.stepLine {
                        PrefsText(stepLine, role: .prefsHelp, colour: .fixed(.metaText))
                    }
                    if let lapses = step.lapses {
                        PrefsText(AgentStepsCopy.lapses(lapses, locale: locale), role: .prefsHelp, colour: .fixed(.metaText))
                            .accessibilityElement(children: .ignore).accessibilityLabel(AgentStepsCopy.lapses(lapses, locale: locale))
                    }
                    PrefsButtonRow([
                        PrefsButton(AgentStepsCopy.dontAllow) { perform(.answerStep(step.id, account: step.account, allow: false)) },
                        PrefsButton(AgentStepsCopy.allow, reach: .others) { perform(.answerStep(step.id, account: step.account, allow: true)) },
                    ])
                    .padding(.top, 4)
                }
                .padding(.bottom, 6)
            }
            if failed {
                PrefsStatusLine(AgentStepsCopy.answerFailed).padding(.bottom, 10)
            }
            if let ended {
                PrefsStatusLine(AgentStepsCopy.ended(ended)).padding(.bottom, 10)
            }
        }
    }
}
