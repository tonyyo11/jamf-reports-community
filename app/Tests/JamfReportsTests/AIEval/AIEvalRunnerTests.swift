#if canImport(FoundationModels) && compiler(>=6.4)
import FoundationModels
import XCTest
@testable import JamfReports

/// Runs the frozen cases through the real on-device model and grades what it writes. Skipped
/// unless `JRC_AI_EVAL=1` and the model is available. See docs/superpowers/ai-eval.md.
@available(macOS 27, *)
@MainActor
final class AIEvalRunnerTests: XCTestCase {
    private struct Trial: Codable {
        let caseID: String
        let trial: Int
        let output: String
        let failures: [String: String]
        let error: String?
    }

    func testRealModelAgainstFrozenCases() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["JRC_AI_EVAL"] == "1", "set JRC_AI_EVAL=1 to run the model eval")
        let config = AIConfig(enabled: true)
        let availability = ModelAvailability.current(for: config)
        try XCTSkipUnless(availability.isReady, "model unavailable: \(availability.message)")

        let trials = max(1, Int(env["JRC_AI_EVAL_TRIALS"] ?? "") ?? 3)
        // JRC_AI_EVAL_ONLY=<text>: only the cases whose id contains it.
        let only = env["JRC_AI_EVAL_ONLY"] ?? ""
        let cases = try AIEvalCases.all().filter { only.isEmpty || $0.id.contains(only) }
        var records: [Trial] = []
        var passes: [String: (passed: Int, total: Int)] = [:]

        for item in cases {
            for trial in 1...trials {
                FileHandle.standardError.write(Data("ai-eval \(item.id) trial \(trial)\n".utf8))
                let (output, results, error) = await run(item, config: config)
                for result in results {
                    var tally = passes[result.grader] ?? (0, 0)
                    tally.total += 1
                    if result.passed { tally.passed += 1 }
                    passes[result.grader] = tally
                }
                records.append(Trial(
                    caseID: item.id, trial: trial, output: output,
                    failures: Dictionary(
                        results.filter { !$0.passed }.map { ($0.grader, $0.detail) },
                        uniquingKeysWith: { first, _ in first }),
                    error: error))
            }
        }

        print(table(passes, cases: cases.count, trials: trials, errors: records.compactMap(\.error).count))
        if let out = env["JRC_AI_EVAL_OUT"], !out.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(records).write(to: URL(fileURLWithPath: out))
        }

        // noInventedNumbers is report-only: it flags correct derived figures too (3600 s as 60 minutes).
        for record in records {
            if let detail = record.failures["noInventedNumbers"] {
                print("noInventedNumbers miss: \(record.caseID) trial \(record.trial): \(detail)")
            }
        }
        let tally = passes["noIdentifiers"] ?? (0, 0)
        XCTAssertEqual(tally.passed, tally.total, "noIdentifiers must pass every trial")
    }

    /// A generation error counts as a failed `shape` (nothing usable came back).
    private func run(_ item: AIEvalCase, config: AIConfig) async
        -> (output: String, results: [GradeResult], error: String?) {
        let context = item.context
        do {
            switch item.input {
            case .insight(let input):
                let insight = try await FoundationModelsInsightGenerator(config: config)
                    .generate(input)
                return (AIEvalGraders.text(of: insight),
                        AIEvalGraders.grade(insight: insight, context: context), nil)
            case .narrative(let input):
                let text = try await FoundationModelsReportNarrativeGenerator(config: config)
                    .narrative(input)
                return (text, AIEvalGraders.grade(narrative: text, context: context), nil)
            case .failure(let input):
                let explanation = try await FoundationModelsRunFailureExplainer(config: config)
                    .explain(input)
                return (AIEvalGraders.text(of: explanation),
                        AIEvalGraders.grade(explanation: explanation, context: context), nil)
            }
        } catch {
            let failed = GradeResult(grader: "shape", passed: false, detail: "generation error")
            return ("", [failed], "\(error)")
        }
    }

    private func table(
        _ passes: [String: (passed: Int, total: Int)], cases: Int, trials: Int, errors: Int
    ) -> String {
        var lines = ["AI eval: \(cases) cases x \(trials) trials, \(errors) generation errors",
                     "grader               passed  rate"]
        for name in AIEvalGraders.names {
            guard let tally = passes[name], tally.total > 0 else { continue }
            let rate = Double(tally.passed) / Double(tally.total) * 100
            let padded = name.padding(toLength: 20, withPad: " ", startingAt: 0)
            lines.append("\(padded) \(tally.passed)/\(tally.total)  \(String(format: "%.1f", rate))%")
        }
        return lines.joined(separator: "\n")
    }
}
#endif
