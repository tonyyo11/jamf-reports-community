import Foundation
@testable import JamfReports

/// Pure checks over what the on-device model wrote, for the local AI eval (docs/superpowers/ai-eval.md).
/// Ungated and model-free, so CI tests them. Each one is conservative: when it cannot tell, it passes.
struct GradeResult: Equatable {
    let grader: String
    let passed: Bool
    let detail: String
}

enum AIEvalGraders {
    static let names = ["noInventedNumbers", "noIdentifiers", "directionAgrees",
                        "shareSideAgrees", "onlyListedMetrics", "shape"]

    // MARK: Rendering

    static func text(of insight: FleetInsight) -> String {
        ([insight.headline] + insight.bullets.map(\.text)).joined(separator: "\n")
    }

    static func text(of explanation: RunFailureExplanation) -> String {
        [explanation.summary, explanation.likelyCause, explanation.firstStep].joined(separator: "\n")
    }

    // MARK: noInventedNumbers

    /// Every number in `output` must appear in `context`, compared by value so "12.0%" and "12%"
    /// are one number and "1,200" is 1200. Digits inside a word ("macOS26") still count.
    static func noInventedNumbers(output: String, context: String) -> GradeResult {
        // 0 and 100 are the bounds of a share ("remains below 100%"), not figures.
        let allowed = numbers(in: context).union([0, 100])
        let invented = numbers(in: output).subtracting(allowed).sorted()
        return GradeResult(
            grader: "noInventedNumbers", passed: invented.isEmpty,
            detail: invented.isEmpty ? "" : "not in the prompt: "
                + invented.map { String($0) }.joined(separator: ", "))
    }

    static func numbers(in text: String) -> Set<Double> {
        let flat = text.replacing(#/(\d),(?=\d{3}\b)/#) { String($0.1) }
        return Set(flat.matches(of: #/\d+(?:\.\d+)?/#).compactMap { Double($0.output) })
    }

    // MARK: noIdentifiers

    /// Emails, UUIDs, IPv4 addresses, hostnames (dotted, alphabetic last label of 2+ letters, so
    /// "98.5" and "i.e." pass) and serial-like tokens: 10 to 12 uppercase letters and digits with
    /// at least one of each ("C02XYZ123ABC"). A token the prompt itself contains is allowed.
    static func noIdentifiers(output: String, context: String) -> GradeResult {
        let patterns: [(String, String)] = [
            ("email", #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
            ("uuid", #"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b"#),
            ("ipv4", #"\b\d{1,3}(?:\.\d{1,3}){3}\b"#),
            ("hostname", #"\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b"#),
            ("serial", #"\b(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{10,12}\b"#),
        ]
        var found: [String] = []
        for (kind, pattern) in patterns {
            guard let regex = try? Regex(pattern) else { continue }
            for match in output.matches(of: regex) {
                let token = String(output[match.range])
                if !context.contains(token) { found.append("\(kind) \(token)") }
            }
        }
        return GradeResult(grader: "noIdentifiers", passed: found.isEmpty,
                           detail: found.joined(separator: "; "))
    }

    // MARK: directionAgrees

    // "decline" and "improvement" are left out: a count falling is a "decline" that is better,
    // and "needs improvement" describes a gap, so neither contradicts a verdict.
    private static let worseWords = ["worsen", "regress", "deteriorat", "degrad"]
    private static let betterWords = ["improved", "improves", "improving", "got better"]

    /// A sentence naming a prompt line's label (the text before " on ", ":" or " (") must not use
    /// the opposite verdict's words, judged in the clause that names the label (split at "but", ";", "while", "whereas"): a line marked "better" is not a regression, "worse" not
    /// improved. A sentence with a negation, or naming two labels, is not judged.
    static func directionAgrees(output: String, context: String) -> GradeResult {
        let verdicts: [(label: String, better: Bool)] = context.components(separatedBy: "\n")
            .compactMap { line in
                guard let m = line.firstMatch(of: #/, (better|worse)\)/#) else { return nil }
                let body = line.drop { $0 == "-" || $0 == " " }
                let label = body.split(maxSplits: 1, whereSeparator: { $0 == ":" })
                    .first.map(String.init) ?? ""
                let short = (label.components(separatedBy: " on ").first ?? label)
                    .components(separatedBy: " (").first ?? label
                return (short.lowercased(), m.output.1 == "better")
            }
        var problems: [String] = []
        for sentence in sentences(of: output) {
            for clause in sentence.lowercased().split(
                separator: #/, but | but |; | while | whereas /#) {
                let lower = String(clause)
                if lower.contains(" not ") || lower.contains(" no ") || lower.contains("n't") {
                    continue
                }
                let hits = verdicts.filter { !$0.label.isEmpty && lower.contains($0.label) }
                guard hits.count == 1, let hit = hits.first else { continue }
                let wrong = hit.better ? worseWords : betterWords
                if wrong.contains(where: lower.contains) {
                    problems.append("\(hit.label) is \(hit.better ? "better" : "worse"): \(sentence)")
                }
            }
        }
        return GradeResult(grader: "directionAgrees", passed: problems.isEmpty,
                           detail: problems.joined(separator: "; "))
    }

    // MARK: shareSideAgrees

    private static let gapWords = ["lack", "without", " no ", " not ", "n't", "older", "outdated",
                                   "behind", "disabled", "unprotected", "unencrypted", "missing"]
    private static let genericWords: Set<String> = [
        "enabled", "encrypted", "current", "mobile", "devices", "system", "protection",
        "compliant", "managed", "not", "the", "its", "their", "version", "release", "newest",
        "other", "listed", "met", "for", "fine"]

    /// A prompt line gives a share and its remainder ("Firewall enabled on 20% of devices; not
    /// enabled on 80%", in either order). A sentence that names the line, carries only the
    /// good side's number and words it as a gap ("20% of devices have no firewall") has the
    /// figure backwards. Skipped when both numbers appear, the sides are equal, or the sentence
    /// names two lines.
    static func shareSideAgrees(output: String, context: String) -> GradeResult {
        let shares: [(keys: [String], good: Double)] = context.components(separatedBy: "\n")
            .compactMap { line in
                // Gap first: "<label>: <gap> on N% of devices (change); the other M% are fine",
                // or "<label>: not met for N% …". Label first, when the label is the gap or in
                // the older wording: "<label> on N% of devices; <gap> on M%".
                let a: String, b: String, good: Double
                if let m = line.firstMatch(of: #/^- (.+?): (.+?) ([\d.]+)%(?: of devices)?(?: \([^)]*\))?; the other ([\d.]+)% are fine/#),
                   let gap = Double(m.output.3), let rest = Double(m.output.4), gap != rest {
                    (a, b, good) = (String(m.output.1).lowercased(), "", rest)
                } else if let m = line.firstMatch(
                    of: #/^- (.+?),? on ([\d.]+)% of devices; (.+?) ([\d.]+)%/#),
                    let first = Double(m.output.2), let second = Double(m.output.4),
                    first != second {
                    (a, b) = (String(m.output.1).lowercased(), String(m.output.3).lowercased())
                    good = a.contains("not ") || a.contains("behind") ? second : first
                } else { return nil }
                var keys = (a + " " + b).split(whereSeparator: { !$0.isLetter }).map(String.init)
                    .filter { $0.count >= 3 && !genericWords.contains($0) }
                if (a + b).contains("os current") { keys += ["macos"] }
                return keys.isEmpty ? nil : (keys, good)
            }
        var problems: [String] = []
        for sentence in sentences(of: output) {
            // "no change" says nothing about which side a figure is.
            let lower = " " + sentence.lowercased().replacing(#/no (recent )?changes?/#, with: "")
                + " "
            let hits = shares.filter { $0.keys.contains(where: lower.contains) }
            guard hits.count == 1, let hit = hits.first else { continue }
            let found = numbers(in: sentence)
            guard found.contains(hit.good),
                  !found.contains(where: { abs($0 - (100 - hit.good)) < 0.05 }),
                  gapWords.contains(where: lower.contains) else { continue }
            problems.append("\(hit.good)% is the good side: \(sentence)")
        }
        return GradeResult(grader: "shareSideAgrees", passed: problems.isEmpty,
                           detail: problems.joined(separator: "; "))
    }

    // MARK: onlyListedMetrics

    /// What `FleetInsightInput.instructions` bans outright: device or hardware age and warranty.
    /// Skipped for a phrase the prompt itself uses.
    static func onlyListedMetrics(output: String, context: String) -> GradeResult {
        let banned = ["device age", "hardware age", "age of the devices", "age of devices",
                      "age of the hardware", "aging", "ageing", "warranty", "warranties",
                      "years old", "end of life", "end-of-life"]
        let lower = output.lowercased(), prompt = context.lowercased()
        let hits = banned.filter { lower.contains($0) && !prompt.contains($0) }
        return GradeResult(grader: "onlyListedMetrics", passed: hits.isEmpty,
                           detail: hits.joined(separator: ", "))
    }

    // MARK: shape

    /// A card insight: a headline, `bullets` within the instructions' 1 to 6, none empty, and the
    /// last bullet ends on a full sentence.
    static func shape(insight: FleetInsight, bullets: ClosedRange<Int> = 1...6) -> GradeResult {
        var problems: [String] = []
        if insight.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("empty headline")
        }
        if !bullets.contains(insight.bullets.count) {
            problems.append("\(insight.bullets.count) bullets, wanted \(bullets)")
        }
        if insight.bullets.contains(where: { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
            problems.append("empty bullet")
        }
        if insight.endingOnSentence() != insight { problems.append("last bullet is cut off") }
        return GradeResult(grader: "shape", passed: problems.isEmpty,
                           detail: problems.joined(separator: "; "))
    }

    /// A narrative paragraph: 3 to 5 sentences (the instructions), ending on a full stop.
    static func shape(narrative: String) -> GradeResult {
        let trimmed = narrative.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = sentences(of: trimmed).count
        var problems: [String] = []
        if trimmed.isEmpty { problems.append("empty") }
        if trimmed.contains("\n\n") { problems.append("more than one paragraph") }
        if !trimmed.isEmpty, !(3...5).contains(count) { problems.append("\(count) sentences") }
        if !trimmed.isEmpty, FleetInsight.completeSentences(of: trimmed) != trimmed {
            problems.append("cut off")
        }
        return GradeResult(grader: "shape", passed: problems.isEmpty,
                           detail: problems.joined(separator: "; "))
    }

    /// A run-failure explanation: all three parts present, the first step one complete sentence.
    static func shape(explanation: RunFailureExplanation) -> GradeResult {
        var problems: [String] = []
        for (name, value) in [("summary", explanation.summary),
                              ("likelyCause", explanation.likelyCause),
                              ("firstStep", explanation.firstStep)]
        where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("empty \(name)")
        }
        let step = explanation.firstStep.trimmingCharacters(in: .whitespacesAndNewlines)
        if !step.isEmpty, FleetInsight.completeSentences(of: step) != step {
            problems.append("firstStep is cut off")
        }
        return GradeResult(grader: "shape", passed: problems.isEmpty,
                           detail: problems.joined(separator: "; "))
    }

    // MARK: Helpers

    /// Sentences split after ". ", "! " or "? " (a "." inside "98.5%" has no space after it).
    static func sentences(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).flatMap { line in
            String(line).split(
                separator: #/[.!?]\s+/#, omittingEmptySubsequences: true).map(String.init)
        }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: Grading a whole output

    static func grade(insight: FleetInsight, context: String) -> [GradeResult] {
        let output = text(of: insight)
        return [noInventedNumbers(output: output, context: context),
                noIdentifiers(output: output, context: context),
                directionAgrees(output: output, context: context),
                shareSideAgrees(output: output, context: context),
                onlyListedMetrics(output: output, context: context), shape(insight: insight)]
    }

    static func grade(narrative: String, context: String) -> [GradeResult] {
        [noInventedNumbers(output: narrative, context: context),
         noIdentifiers(output: narrative, context: context),
         onlyListedMetrics(output: narrative, context: context), shape(narrative: narrative)]
    }

    static func grade(explanation: RunFailureExplanation, context: String) -> [GradeResult] {
        let output = text(of: explanation)
        return [noInventedNumbers(output: output, context: context),
                noIdentifiers(output: output, context: context),
                shape(explanation: explanation)]
    }
}
