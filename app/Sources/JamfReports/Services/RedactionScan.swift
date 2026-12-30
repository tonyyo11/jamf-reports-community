import Foundation

/// How the redactors run an expression over a text. When the scan reports that it did not read to
/// the end, the text from the last find on counts as unread and is withheld, and with an
/// expression that did not compile (`nil`) all of it. `CredentialMaskingTests` names the few
/// calls that do not come through here.
enum RedactionScan {
    static let unreadMark = "REDACTED_REST"

    /// A redactor's own expression. A debug build, and with it every test, stops at one that does
    /// not compile; a release build goes on, and `matches` withholds what it would have read.
    static func compiled(
        _ pattern: String, _ options: NSRegularExpression.Options = []
    ) -> NSRegularExpression? {
        let made = try? NSRegularExpression(pattern: pattern, options: options)
        assert(made != nil, "no regular expression: \(pattern)")
        return made
    }

    /// `rule` is what the log calls the expression. Never its pattern, which can hold names.
    static func matches(
        of regex: NSRegularExpression?, in text: String,
        options: NSRegularExpression.MatchingOptions = [], range: NSRange? = nil,
        rule: String = #function
    ) -> (found: [NSTextCheckingResult], unread: NSRange?) {
        let range = range ?? NSRange(location: 0, length: (text as NSString).length)
        guard let regex else {
            noteUnread(rule, from: range.location)
            return ([], range)
        }
        var found: [NSTextCheckingResult] = []
        var gaveUp = false
        regex.enumerateMatches(
            in: text, options: options.union(.reportCompletion), range: range
        ) { match, flags, stop in
            if let match {
                found.append(match)
                stop.pointee = ObjCBool(options.contains(.anchored))
            }
            if flags.contains(.internalError) { gaveUp = true }
        }
        guard gaveUp else { return (found, nil) }
        let end = found.last.map { NSMaxRange($0.range) } ?? range.location
        noteUnread(rule, from: end)
        return (found, NSRange(location: end, length: NSMaxRange(range) - end))
    }

    private static func noteUnread(_ rule: String, from offset: Int) {
        AppLogger.collect.warning(
            """
            redaction: \(rule, privacy: .public) read no further than \(offset); \
            the rest of the text is withheld
            """)
    }

    /// `text` with `secret`, an address or an ID the app holds as text, replaced by `mark`. The
    /// two searches do not find the same places, so both are needed.
    static func replacing(_ secret: String, in text: String, with mark: String) -> String {
        text.replacingOccurrences(of: secret, with: mark, options: .literal)
            .replacingOccurrences(of: secret, with: mark)
    }

    /// `text` with each find replaced, and `unreadMark` for what was not read.
    static func replacing(
        _ regex: NSRegularExpression?, in text: String, rule: String = #function,
        with replacement: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let (found, unread) = matches(of: regex, in: text, rule: rule)
        guard !found.isEmpty || unread != nil else { return text }
        let whole = text as NSString
        var out = ""
        var end = 0
        for match in found {
            out += whole.substring(
                with: NSRange(location: end, length: match.range.location - end))
            out += replacement(match, whole)
            end = NSMaxRange(match.range)
        }
        return out + (unread == nil ? whole.substring(from: end) : unreadMark)
    }

    static func replacing(
        _ regex: NSRegularExpression?, in text: String, withTemplate template: String,
        rule: String = #function
    ) -> String {
        replacing(regex, in: text, rule: rule) { match, _ in
            regex?.replacementString(for: match, in: text, offset: 0, template: template) ?? ""
        }
    }
}
