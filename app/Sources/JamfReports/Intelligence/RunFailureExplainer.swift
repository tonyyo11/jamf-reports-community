import Foundation

// MARK: - Seam (ungated — exists on every OS/toolchain)

/// Turns a redacted failed-run log excerpt into a plain-language explanation.
/// Mirrors the `FleetInsightGenerator` seam idiom; conformers are the gated
/// `FoundationModelsRunFailureExplainer` (on-device model ONLY) and
/// `StubRunFailureExplainer` (deterministic, no model).
protocol RunFailureExplaining: Sendable {
    func explain(_ input: RunFailureInput) async throws -> RunFailureExplanation
}

/// Portable explanation result. Plain `Sendable` value — never carries
/// `@Generable`; the gated companion maps INTO this type across the seam.
struct RunFailureExplanation: Sendable, Equatable {
    var summary: String
    var likelyCause: String
    var firstStep: String
}

// MARK: - Input (redaction enforced at construction)

/// The data the explainer diagnoses from. PRIVACY INVARIANT: the initializer is
/// private and the only way to construct a value is `build(...)`, which applies
/// FULL redaction (`LogRedactor.redactedForSharing`: the credential patterns, the
/// PII pass of hostnames, emails, serials and usernames, and `profile`'s workspace
/// names, logins, IDs and server) and tail-truncates BEFORE
/// storing — an unredacted log excerpt is unconstructable by design.
struct RunFailureInput: Sendable {
    /// Redacted, length-capped run label (free text from a log filename).
    let label: String
    let exitCode: Int32?
    /// Formatted from a `Date` at construction — never free text, so the prompt
    /// can't be injected through it (the T-23 discipline).
    let dateRange: String
    /// Last `maxExcerptLines` lines of the log, fully redacted.
    let redactedLogExcerpt: String

    static let maxExcerptLines = 200

    /// The sentence standing for text this input could not safely carry, or nil. A stored run
    /// record may hold either one, whatever holds now.
    var withheldSentence: String? {
        AttentionItem.withheldTexts.first { redactedLogExcerpt.contains($0) }
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private init(label: String, exitCode: Int32?, dateRange: String, redactedLogExcerpt: String) {
        self.label = label
        self.exitCode = exitCode
        self.dateRange = dateRange
        self.redactedLogExcerpt = redactedLogExcerpt
    }

    /// The ONLY constructor. Redacts every free-text field before storing. `profile` is the
    /// workspace the run belongs to, nil in demo mode (nothing real to seed).
    static func build(
        label: String, exitCode: Int32?, runDate: Date, rawLog: String, profile: String?
    ) -> RunFailureInput {
        let (name, listed) = LogRedactor.noticingGaps {
            String(LogRedactor.redactedForSharing(label, profile: profile).prefix(120))
        }
        return RunFailureInput(
            label: listed ? name : AttentionItem.withheldText,
            exitCode: exitCode,
            dateRange: dateFormatter.string(from: runDate),
            redactedLogExcerpt: redactedExcerpt(from: rawLog, profile: profile)
        )
    }

    /// The redaction a shared log gets, then the last `maxExcerptLines`: the credential patterns
    /// plus the full-PII text pass (hostnames, emails, serials, usernames), seeded with
    /// `profile`'s names, logins, IDs and server. Logs are the one AI input class with residual
    /// PII risk, so every tier runs unconditionally. Cut first, and the line that names a secret
    /// is gone.
    static func redactedExcerpt(from rawLog: String, profile: String?) -> String {
        let (shared, listed) = LogRedactor.noticingGaps {
            LogRedactor.redactedForSharing(rawLog, profile: profile)
        }
        // With a name unread, none of the run's text is handed on.
        guard listed else { return AttentionItem.withheldText }
        return shared.components(separatedBy: "\n").suffix(maxExcerptLines)
            .joined(separator: "\n")
    }

    /// Prompt context for the model. Budgeting keeps the header and the NEWEST
    /// excerpt lines (the failure evidence is at the tail, unlike the fleet
    /// insight's head-weighted `budget`).
    func promptContext(maxApproxTokens: Int = 1_500) -> String {
        let header = [
            "Scheduled run \"\(label)\" on \(dateRange) failed.",
            "Exit code: \(exitCode.map { String($0) } ?? "unknown").",
            "Redacted log excerpt (newest lines last):",
        ]
        return Self.budgetTail(
            header: header,
            excerpt: redactedLogExcerpt.components(separatedBy: "\n"),
            maxApproxTokens: maxApproxTokens
        )
    }

    /// `FleetInsightInput.charsPerToken` heuristic (as `FleetInsightInput.budget`), but keeps
    /// trailing excerpt lines and drops from the FRONT; always keeps at least
    /// one excerpt line so the failure line is never budgeted away.
    static func budgetTail(header: [String], excerpt: [String], maxApproxTokens: Int) -> String {
        let maxChars = max(0, maxApproxTokens) * FleetInsightInput.charsPerToken
        var used = header.reduce(0) { $0 + $1.count + 1 }
        var kept: [String] = []
        for line in excerpt.reversed() {
            let cost = line.count + 1
            if used + cost > maxChars, !kept.isEmpty { break }
            kept.append(line)
            used += cost
        }
        return (header + kept.reversed()).joined(separator: "\n")
    }
}

// MARK: - Stub (ungated — no model, deterministic)

/// Backs the seam when AI is disabled/unavailable or on a toolchain without
/// FoundationModels. Mirrors `StubInsightGenerator`.
struct StubRunFailureExplainer: RunFailureExplaining {
    /// When set, explains WHY the stub is in play. nil = neutral placeholder.
    let availability: ModelAvailability?

    init(availability: ModelAvailability? = nil) {
        self.availability = availability
    }

    func explain(_ input: RunFailureInput) async throws -> RunFailureExplanation {
        RunFailureExplanation(
            summary: availability?.message ?? "AI insights are not enabled for this profile.",
            likelyCause: "",
            firstStep: ""
        )
    }
}

// MARK: - Factory (ungated signature; FM branch is gated)

/// Picks the conformer for a config + resolved availability.
///
/// PRIVACY: logs are the one input class with residual PII risk. The only model
/// the real explainer constructs is the on-device `SystemLanguageModel`, so a
/// log excerpt has no off-box path whatever `tier` says.
@MainActor
func makeRunFailureExplainer(
    config: AIConfig,
    availability: ModelAvailability
) -> any RunFailureExplaining {
    guard config.isUsable else { return StubRunFailureExplainer(availability: .disabledByConfig) }
    guard availability.isReady else { return StubRunFailureExplainer(availability: availability) }

    #if canImport(FoundationModels) && compiler(>=6.4)
    if #available(macOS 27, *) {
        return FoundationModelsRunFailureExplainer(config: config)
    }
    #endif
    return StubRunFailureExplainer(availability: .requiresMacOS27)
}

// MARK: - Gated FoundationModels implementation (macOS 27 only)

// Same gate discipline as FoundationModelsInsightGenerator: `compiler(>=6.4)`
// is the real discriminator (Xcode 27 only); on the default toolchain this
// whole block elides and the seam is served by StubRunFailureExplainer.
#if canImport(FoundationModels) && compiler(>=6.4)
import FoundationModels

/// On-device-ONLY explainer: the one model it constructs is
/// `SystemLanguageModel.default`, so a log excerpt is never sent off-box.
@available(macOS 27, *)
struct FoundationModelsRunFailureExplainer: RunFailureExplaining {
    let config: AIConfig

    private static let instructions = """
    You are diagnosing a failed scheduled run of a Mac fleet-reporting tool.
    Diagnose ONLY from the provided log excerpt; never invent commands, file
    paths, or facts that are not present in the log. Produce a one-sentence
    plain-language summary of the failure, the single most likely cause, and
    exactly one concrete first troubleshooting step for the admin.
    """

    func explain(_ input: RunFailureInput) async throws -> RunFailureExplanation {
        // A model's account of a withheld log would read as one of the run.
        if let sentence = input.withheldSentence {
            throw FleetInsightError.generationFailed(LShown(sentence))
        }
        let tier = config.resolvedTier.rawValue
        AppLogger.platform.notice(
            "Run failure explanation requested (tier=\(tier, privacy: .public))")

        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            throw FleetInsightError.unavailable(ModelAvailability.map(model.availability))
        }

        do {
            return try await respond(model: model, input: input)
        } catch let error as FleetInsightError {
            throw error
        } catch {
            AppLogger.platform.error(
                "Run failure explanation failed: \(error.englishDescription, privacy: .private)")
            throw FleetInsightError.generationFailed(
                FoundationModelsInsightGenerator.userMessage(for: error))
        }
    }

    /// Same capability probes as `FoundationModelsInsightGenerator.respond`:
    /// plain text when guided generation is unsupported (whole response into
    /// `summary`), reasoning options only when advertised.
    private func respond(
        model: SystemLanguageModel, input: RunFailureInput
    ) async throws -> RunFailureExplanation {
        let caps = model.capabilities
        let guided = caps.contains(.guidedGeneration)
        return try await PromptFit.run(
            model: model, instructions: Self.instructions,
            schema: guided ? FleetIntelligence.GeneratedRunFailureExplanation.generationSchema : nil,
            render: { input.promptContext(maxApproxTokens: $0) }
        ) { prompt in
            let session = LanguageModelSession(model: model, instructions: Self.instructions)
            guard guided else {
                let response = try await session.respond(to: prompt, options: PromptFit.options)
                return RunFailureExplanation(
                    summary: response.content, likelyCause: "", firstStep: "")
            }
            if caps.contains(.reasoning) {
                let response = try await session.respond(
                    to: prompt,
                    generating: FleetIntelligence.GeneratedRunFailureExplanation.self,
                    options: PromptFit.options,
                    contextOptions: ContextOptions(
                        reasoningLevel: config.resolvedReasoningLevel.asContextReasoningLevel)
                )
                return FleetIntelligence.map(response.content)
            }
            let response = try await session.respond(
                to: prompt,
                generating: FleetIntelligence.GeneratedRunFailureExplanation.self,
                options: PromptFit.options
            )
            return FleetIntelligence.map(response.content)
        }
    }
}

// MARK: - Gated @Generable companion

@available(macOS 27, *)
extension FleetIntelligence {
    /// Structured-output companion for guided generation. Lives inside the gate
    /// (`@Generable`/`@Guide` are macOS 26+; the layer is gated at 27); maps 1:1 to the
    /// portable `RunFailureExplanation`.
    @Generable
    struct GeneratedRunFailureExplanation {
        @Guide(description: "One-sentence plain-language summary of why the run failed.")
        var summary: String
        @Guide(description: "The single most likely cause, based only on the log excerpt.")
        var likelyCause: String
        @Guide(description: "One concrete first troubleshooting step for the admin.")
        var firstStep: String
    }

    /// Map the guided-generation value into the portable seam model.
    static func map(_ generated: GeneratedRunFailureExplanation) -> RunFailureExplanation {
        RunFailureExplanation(
            summary: generated.summary,
            likelyCause: generated.likelyCause,
            firstStep: generated.firstStep
        )
    }
}
#endif
