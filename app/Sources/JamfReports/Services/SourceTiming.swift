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

    /// The longest time a saved command may claim, in seconds: the file is read back from disk,
    /// so a damaged or hand-made value must not reach the card's arithmetic.
    static let maxSeconds = 86_400.0

    /// `login` as a command stores it: only a name the launcher accepts (`ProfileService.isValid`,
    /// which also bounds its bytes), else nil. A name it refuses started nothing, and the name
    /// comes from a config.yaml a peer can write, so it must not reach the file, or push it past
    /// the read cap where the card and the bundle would refuse the result the run just saved.
    static func storable(login: String) -> String? {
        ProfileService.isValid(login) ? login : nil
    }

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
        /// The jamf-cli profile the command was started as: the name config.yaml holds for the
        /// row's product (`--profile`), never an account, a URL or a token. Nil for a command
        /// that was not started (skipped, held or a launch failure) and for a file saved before
        /// the field existed: unknown, not a default login.
        var login: String?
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
        /// Requests that no response answered; nil when no call was read.
        var callsWithoutResponse: Int?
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
        /// Milliseconds spent before the last attempt began: the silence of each attempt jamf-cli
        /// gave up on and the pause after it (`SourceTimingParser.Notice`). `headersMs` and
        /// `totalMs` are the last attempt's alone. Nil when no such retry was seen, or when the
        /// response that ended the call could not be told from another open request's.
        var retryWaitMs: Int?

        /// True when a wait was seen but could not be told from another open request's, so it
        /// was dropped and the call's elapsed time is unknown; nil otherwise and in older files.
        var retryWaitUnknown: Bool?

        /// The end of the body when known, else the headers, from the first request line, so a
        /// retried read counts the attempts jamf-cli gave up on. Nil when unknown.
        var elapsedMs: Int? { retryWaitUnknown == true ? nil : leastElapsedMs }

        /// The known part of the elapsed time: all of it unless a wait was dropped.
        var leastElapsedMs: Int? {
            (totalMs ?? headersMs).map {
                let (sum, overflow) = $0.addingReportingOverflow(max(0, retryWaitMs ?? 0))
                return overflow ? Int.max : sum
            }
        }

        /// A request nothing answered ranks above every answered call, then one whose time is
        /// unknown after a retry: a reader most needs both, and neither has a time to rank by.
        fileprivate var slowRank: Int {
            status == nil ? Int.max : retryWaitUnknown == true ? Int.max - 1 : elapsedMs ?? -1
        }
    }

    /// False for a record whose times could not come from a run (not finite, negative or over a
    /// day) or that names a login no run could have started. `load` refuses such a file as
    /// unreadable, as it refuses any other damaged one.
    var isWithinBounds: Bool {
        commands.allSatisfy { command in
            [command.wallSeconds, command.throttleWaitSeconds].allSatisfy {
                $0.map { $0.isFinite && (0...Self.maxSeconds).contains($0) } ?? true
            } && (command.login.map(ProfileService.isValid) ?? true)
        }
    }

    /// The `count` slowest calls, in arrival order, unanswered requests first. The cut is made on
    /// elapsed time, so a long run never drops the call a reader is looking for; a tie keeps the
    /// earlier call.
    static func slowest(_ all: [Call], keeping count: Int) -> [Call] {
        guard all.count > count else { return all }
        let kept = all.indices.sorted {
            let (a, b) = (all[$0].slowRank, all[$1].slowRank)
            return a != b ? a > b : $0 < $1
        }.prefix(count)
        return kept.sorted().map { all[$0] }
    }

    /// The record cut to encode within `limit` bytes: every command's fastest calls go first, and
    /// `callsSeen` still says how many there were. Five saturated commands pass the 1 MB read cap
    /// otherwise, and the card and the bundle would refuse the file the run just saved.
    func fitting(limit: Int) throws -> SourceTiming {
        var record = self
        while try Self.encoder().encode(record).count > limit,
              record.commands.contains(where: { !$0.calls.isEmpty }) {
            for index in record.commands.indices {
                let calls = record.commands[index].calls
                record.commands[index].calls = Self.slowest(calls, keeping: calls.count / 2)
            }
        }
        return record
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

    /// The record in `data` when it is this schema and within the stored bounds, else nil: the
    /// one test the card, the bundle and the log redactor's seed share for "a file a run wrote".
    static func validated(from data: Data) -> SourceTiming? {
        guard let record = try? decoder().decode(SourceTiming.self, from: data),
              record.schema == schema, record.isWithinBounds else { return nil }
        return record
    }
}
