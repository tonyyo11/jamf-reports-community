import Foundation

/// One Source timing run: per command, the HTTP calls jamf-cli's `-v` stderr reported, reduced
/// to allow-listed fields (`SourceTimingParser`). English throughout: the file is read by the
/// diagnostic bundle and a support reader, never shown through the string catalog. Every measured
/// field is Optional until a line reports it, so an absent value is never read as zero.
struct SourceTiming: Codable, Equatable, Sendable {
    /// The release that added the `-v` lines the parser reads (`jamf-cli-versions.md`).
    static let minimumJamfCLI = "1.38.0"
    /// Calls kept per command; the rest are counted in `callsSeen`.
    static let callCap = 1_000
    /// Commands one run may time, so five at the longest limit stay under the hold's give-up.
    static let commandCap = 5
    static let schema = 1

    var schema = SourceTiming.schema
    var startedAt: Date
    var jamfCLIVersion: String?
    var commands: [Command]

    enum Outcome: String, Codable, Sendable {
        case finished
        /// The command ran into its limit; the calls read before that are kept.
        case stoppedAtLimit
        case cancelled
        case launchFailed
        /// Not run: the plan rebuilt at run start no longer offers the row.
        case skipped
    }

    struct Command: Codable, Equatable, Sendable {
        var kind: String
        var product: String
        /// The command as Data Sources shows it (`CollectSourcesPlan.Source.command`).
        var command: String
        var outcome: Outcome
        var exitCode: Int?
        var wallSeconds: Double?
        /// Calls the stderr described, before the cap; `calls.count` is at most `callCap`.
        var callsSeen: Int
        /// stderr lines that were not an allow-listed shape, counted and never stored.
        var droppedLines: Int
        /// Time spent in the gateway rate-limit waits (`--- waited` lines).
        var throttleWaitSeconds: Double?
        /// Sums over every call seen, computed before the cap so a capped run still totals.
        var approxBytesTotal: Int?
        var nonSuccessCalls: Int?
        var retriedCalls: Int?
        var calls: [Call]
    }

    struct Call: Codable, Equatable, Sendable {
        var method: String?
        /// Templated: `{id}` for every segment that is not a plain word or a version.
        var path: String?
        var page: Int?
        var pageSize: Int?
        /// Nil when no response line came (shown as "no response", never as 0).
        var status: Int?
        /// Time to the response headers, in milliseconds.
        var headersMs: Int?
        /// Time to the end of the body, from the `[resp body …]` line.
        var totalMs: Int?
        /// jamf-cli's rounded size text (`73.3 KB`); `approxBytes` is derived from it.
        var size: String?
        var approxBytes: Int?
        /// False for a `read, not drained` body; nil when no body line named it.
        var drained: Bool?
        var retry: Int?

        /// What the slowest-call choice and the card compare: the end of the body when known,
        /// else the headers; nil is the least.
        var elapsedMs: Int? { totalMs ?? headersMs }
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
