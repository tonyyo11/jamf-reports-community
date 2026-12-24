import CryptoKit
import Foundation
import Synchronization

/// A read of a file another Mac can write, bounded in size and type. The file is opened once
/// (non-blocking, so a FIFO planted at the name cannot hang the open), its type is checked on
/// that descriptor, and the bytes come from the same descriptor, so the check and the read
/// cannot be about two different files.
enum BoundedFile {

    enum Failure: LocalizedError, Equatable {
        /// A FIFO, device, socket or directory.
        case notRegular
        /// More than `limit` bytes; `read` stopped at `limit + 1`.
        case tooLarge
        /// `open` or `read` failed with this errno (ENOENT is a missing file).
        case unreadable(Int32)

        var errorDescription: String? {
            switch self {
            case .notRegular: "not a regular file"
            case .tooLarge: "larger than the read limit"
            case .unreadable(let code): "could not be read: \(String(cString: strerror(code)))"
            }
        }

        /// Why a report or log line says a snapshot was left out: fixed English words, never a
        /// path, a link's destination or the system's own message.
        var refusalReason: String {
            switch self {
            case .notRegular: "not a regular file"
            case .tooLarge: "larger than the read limit"
            case .unreadable(let code):
                switch code {
                case ELOOP: "a link, which is not followed"
                case EMLINK: "a file with more than one link"
                default: "could not be read (error \(code))"
                }
            }
        }
    }

    /// At most `limit` bytes of the regular file at `url`. With `followSymlinks` false a link at
    /// the final path component is refused (`unreadable(ELOOP)`) instead of opened, and a file
    /// with more than one hard link is refused (`unreadable(EMLINK)`) and logged. With `root`,
    /// `url` must sit below it: a link anywhere below `root` is refused too when not following,
    /// and the opened file's real path must be inside `root`'s, else `unreadable(ELOOP)`.
    static func read(
        _ url: URL, limit: Int, followSymlinks: Bool = true, inside root: URL? = nil
    ) throws -> Data {
        let descriptor = try openRegular(url, followSymlinks: followSymlinks, inside: root)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: limit + 1) ?? Data()
        } catch {
            throw Failure.unreadable(EIO)
        }
        guard data.count <= limit else { throw Failure.tooLarge }
        return data
    }

    /// The last `limit` bytes of the regular file at `url` and whether the file was longer. Same
    /// open as `read` (non-blocking, type checked on the descriptor), for logs that may be large.
    static func readTail(
        _ url: URL, limit: Int, followSymlinks: Bool = false
    ) throws -> (data: Data, truncated: Bool) {
        let descriptor = try openRegular(url, followSymlinks: followSymlinks, inside: nil)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Failure.unreadable(errno) }
        let size = UInt64(max(info.st_size, 0))
        let truncated = size > UInt64(limit)
        do {
            try handle.seek(toOffset: truncated ? size - UInt64(limit) : 0)
            return (try handle.read(upToCount: limit) ?? Data(), truncated)
        } catch {
            throw Failure.unreadable(EIO)
        }
    }

    /// The line a reader puts before a tail `readTail` cut, so a cut log never reads as a short
    /// or an empty one.
    static let cutNotice = "[truncated — showing tail]"

    /// How much more than it keeps `redactedTail` reads, so a pattern whose key sits before the
    /// cut (`Bearer` on the line above its token) still matches what follows it.
    static let tailContext = 64 * 1024

    /// The last `limit` bytes of the regular file at `url` as `redact` leaves them, and whether
    /// any of the file is missing from them. `redact` reads more than is kept and the cut is made
    /// in its output, at a line start: cut first, and the line that names a secret is gone. With
    /// no `redact` it is `readTail`.
    static func redactedTail(
        _ url: URL, limit: Int, redact: ((Data) -> String)?
    ) throws -> (data: Data, truncated: Bool) {
        guard let redact else { return try readTail(url, limit: limit) }
        let (read, windowCut) = try readTail(url, limit: limit + tailContext)
        // The window's cut first line is read, since it may name the next one, and then dropped.
        // A cut inside a character leaves continuation bytes no decoder should see.
        let window = windowCut ? Data(read.drop { $0 & 0xC0 == 0x80 }) : read
        var kept = wholeLines(Data(redact(window).utf8), truncated: windowCut)
        var truncated = windowCut
        // Judged on the output: redaction can grow a file that fit past the limit.
        if kept.count > limit {
            kept = wholeLines(Data(kept.suffix(limit)), truncated: true)
            truncated = true
        }
        return (kept, truncated)
    }

    /// A tail `readTail` cut starts inside a line. A caller that redacts and shares it drops that
    /// line: a pattern cannot match a key cut in two (`en=<value>` from `token=<value>`).
    static func wholeLines(_ data: Data, truncated: Bool) -> Data {
        guard truncated else { return data }
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")) else { return Data() }
        return data.suffix(from: data.index(after: newline))
    }

    /// An open descriptor on the regular file at `url`, the caller's to close. Non-blocking, so
    /// a FIFO cannot hang the open; the type is checked on the descriptor.
    private static func openRegular(
        _ url: URL, followSymlinks: Bool, inside root: URL?
    ) throws -> Int32 {
        let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
        let descriptor: Int32
        if let root {
            descriptor = try openBelow(root, url, flags: flags, followSymlinks: followSymlinks)
        } else {
            descriptor = open(url.path, flags | (followSymlinks ? 0 : O_NOFOLLOW))
            guard descriptor >= 0 else { throw Failure.unreadable(errno) }
        }
        return try checkedRegular(
            descriptor, name: url.lastPathComponent, followSymlinks: followSymlinks)
    }

    /// `descriptor` when it is open on a regular file; closed and refused otherwise.
    private static func checkedRegular(
        _ descriptor: Int32, name: String, followSymlinks: Bool
    ) throws -> Int32 {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let code = errno
            close(descriptor)
            throw Failure.unreadable(code)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            throw Failure.notRegular
        }
        // A second hard link is a way in that O_NOFOLLOW cannot see; logged, never silent.
        guard followSymlinks || info.st_nlink <= 1 else {
            close(descriptor)
            AppLogger.event(.collect, .error,
                "\(ConfigSchema.displayText(name)) not read: it has "
                    + "\(info.st_nlink) hard links")
            throw Failure.unreadable(EMLINK)
        }
        return descriptor
    }

    // MARK: - In a folder held open

    /// The regular file `name` of the folder open as `folder`: never through a link, a second
    /// hard link refused, and the folder is the one held whatever its path now names.
    private static func openEntry(_ name: String, inFolder folder: Int32) throws -> Int32 {
        let descriptor = openat(folder, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.unreadable(errno) }
        return try checkedRegular(descriptor, name: name, followSymlinks: false)
    }

    /// `read` for that entry.
    static func read(name: String, inFolder folder: Int32, limit: Int) throws -> Data {
        let handle = FileHandle(
            fileDescriptor: try openEntry(name, inFolder: folder), closeOnDealloc: true)
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: limit + 1) ?? Data()
        } catch {
            throw Failure.unreadable(EIO)
        }
        guard data.count <= limit else { throw Failure.tooLarge }
        return data
    }

    /// The SHA-256 of that entry, hashed in chunks; a file over `limit` is refused unread.
    static func sha256Hex(name: String, inFolder folder: Int32, limit: Int) throws -> String {
        let handle = FileHandle(
            fileDescriptor: try openEntry(name, inFolder: folder), closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw Failure.unreadable(errno) }
        let size = Int(max(info.st_size, 0))
        guard size <= limit else { throw Failure.tooLarge }
        guard let hex = digest(handle, size: size) else { throw Failure.unreadable(EIO) }
        return hex
    }

    /// The names in the folder open as `folder`, hidden ones too; nil when it cannot be listed
    /// whole or holds more than `limit`, so it is never taken for an empty one.
    static func entryNames(inFolder folder: Int32, limit: Int) -> [String]? {
        // Its own open file description: `fdopendir` takes the descriptor and moves its offset.
        let own = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard own >= 0 else { return nil }
        guard let stream = fdopendir(own) else {
            close(own)
            return nil
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? names : nil }
            let bytes = withUnsafeBytes(of: entry.pointee.d_name) {
                Array($0.prefix(Int(entry.pointee.d_namlen)))
            }
            // A name that does not come back byte for byte would be acted on as another one
            // (not UTF-8, or a byte order mark a decoder drops): the listing is not whole.
            let name = String(decoding: bytes, as: UTF8.self)
            guard name.utf8.elementsEqual(bytes) else { return nil }
            if name == "." || name == ".." { continue }
            names.append(name)
            guard names.count <= limit else { return nil }
        }
    }

    /// `url` opened relative to `root`. O_NOFOLLOW_ANY on an absolute path would also refuse
    /// `/var` -> `/private/var` and a linked workspace root, so `root` (trusted, its links
    /// followed) is opened first and the flag covers only the components below it.
    private static func openBelow(
        _ root: URL, _ url: URL, flags: Int32, followSymlinks: Bool
    ) throws -> Int32 {
        let rootParts = root.standardizedFileURL.pathComponents
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > rootParts.count, Array(parts.prefix(rootParts.count)) == rootParts
        else { throw Failure.unreadable(ELOOP) }
        let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard rootDescriptor >= 0 else { throw Failure.unreadable(errno) }
        defer { close(rootDescriptor) }
        let relative = parts.dropFirst(rootParts.count).joined(separator: "/")
        let descriptor = openat(
            rootDescriptor, relative, flags | (followSymlinks ? 0 : O_NOFOLLOW_ANY))
        guard descriptor >= 0 else { throw Failure.unreadable(errno) }
        // The kernel's paths for both, so a link followed or a folder moved out mid-walk is caught.
        guard let rootPath = realPath(of: rootDescriptor),
              let filePath = realPath(of: descriptor),
              filePath.count > rootPath.count,
              Array(filePath.prefix(rootPath.count)) == rootPath else {
            close(descriptor)
            throw Failure.unreadable(ELOOP)
        }
        return descriptor
    }

    /// The path components the kernel holds for `descriptor` (`F_GETPATH`).
    private static func realPath(of descriptor: Int32) -> [String]? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).pathComponents
    }

    /// Largest small JSON document worth reading from a folder a peer can write (a run's
    /// status file, a per-run summary): a few hundred bytes to a few KB when genuine.
    static let documentLimit = 1_048_576

    /// Largest cached `pro audit` or group-tools snapshot read for the Audit screen.
    static let snapshotLimit = 64 * 1024 * 1024

    /// Largest inventory snapshot: a large district's `mobile-devices-list`, `computers` or
    /// `ea-results` passes 64 MB.
    static let inventoryLimit = 256 * 1024 * 1024

    /// The kinds whose rows grow with the fleet; every reader of one shares `inventoryLimit`.
    private static let inventoryKinds = [
        "ea-results", "computers", "computers-list", "mobile-devices-list",
        "mobile-device-inventory-details",
        // The per-device scans: one row per device, so 64 MB is passed near 17,000 Macs.
        "ddm-device-status", "mdm-command-health", "school-device-detail",
    ]

    /// A snapshot `readLogged` refused because it is over its read limit. Unreadable is not
    /// absent: a report that leaves the data out has to say this, not "no snapshot found".
    struct SizeRefusal: Sendable, Equatable {
        let kind: String
        let megabytes: Int
        let limitMegabytes: Int

        var sentence: String {
            "the \(kind) snapshot is \(megabytes) MB, over the \(limitMegabytes) MB this Mac reads"
        }
    }

    /// What a report run could not read, or read only in part. A recorded run keeps its own
    /// (`recordingRun`), so a read another task makes meanwhile, such as a screen's, is not
    /// reported by it.
    private final class Reads: Sendable {
        let sizeRefusals = Mutex<[String: SizeRefusal]>([:])
        let otherRefusals = Mutex<[String: OtherRefusal]>([:])
        let partialReads = Mutex<[String: PartialRead]>([:])
        let skippedFolders = Mutex<Set<String>>([])
        /// The kinds whose newest file is one page of a longer list. The loader then finds no
        /// list and says so in its own words; `noteOtherRefusal` puts this cause in their place,
        /// so the file is not taken for a damaged one.
        let onePageKinds = Mutex<Set<String>>([])
    }

    private static let sharedReads = Reads()
    @TaskLocal private static var runReads: Reads?
    private static var reads: Reads { runReads ?? sharedReads }

    static func recordingRun<T: Sendable>(
        isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T
    ) async rethrows -> T {
        try await $runReads.withValue(Reads(), operation: body)
    }

    /// A snapshot a tab loader refused for a reason other than size (a folder where the file
    /// should be, a link, a read error). A file that is not there is no refusal. `kind` is a name
    /// the loader passed, never a folder name a peer wrote; `reason` is `Failure.refusalReason`.
    /// Both are safe to put in a report or a log line.
    struct OtherRefusal: Sendable, Equatable {
        let kind: String
        let reason: String

        var sentence: String { "the \(kind) snapshot was not read: \(reason)" }
    }

    /// A snapshot that was cut off and read up to the cut: every figure from it is a part of
    /// what was collected.
    struct PartialRead: Sendable, Equatable {
        let kind: String
        let rows: Int

        var sentence: String {
            "the \(kind) snapshot is cut off: only "
                + (rows == 1 ? "1 row was read" : "\(rows) rows were read")
        }
    }

    static func kindName(_ kind: String) -> String {
        kind.replacingOccurrences(of: "_", with: "-")
    }

    static func notePartialRead(kind: String, rows: Int) {
        let name = kindName(kind)
        reads.partialReads.withLock { $0[name] = PartialRead(kind: name, rows: rows) }
    }

    static var allPartialReads: [PartialRead] {
        reads.partialReads.withLock { $0.values.sorted { $0.kind < $1.kind } }
    }

    /// The sentence for a cut-off file of `kind`, nil when this run read none.
    static func partialSentence(kind: String) -> String? {
        reads.partialReads.withLock { $0[kindName(kind)] }?.sentence
    }

    /// `text`, with the cut-off sentence after it when the figures beside it are from one.
    static func withPartialNote(_ text: String, kind: String) -> String {
        partialSentence(kind: kind).map { "\(text); \($0)" } ?? text
    }

    /// Old spellings of a kind with a stray link or plain file where the folder would be, which
    /// the picker skipped because another spelling had a snapshot to read; named once per report,
    /// not once per pick.
    /// True the first time `name` is skipped since `resetSizeRefusals`.
    static func noteSkippedFolder(_ name: String) -> Bool {
        reads.skippedFolders.withLock { $0.insert(name).inserted }
    }

    /// The fixed reasons for a file that read but is no list of rows, so a report, the workbook
    /// and the run log word one damaged file alike. `null` is damage only for a kind whose empty
    /// answer is `[]` (`ReportEngine.emptyIsNeverNullKinds`).
    static let notAListReason = "not a list of rows"
    static let unexpectedShapeReason = "not in the shape the report reads"
    static let folderNotUsedReason = "its folder is a link, a plain file or cannot be listed"
    static let nullListReason = "null where a list is expected"
    static let undatedReason = "its date cannot be trusted"
    static let onePageReason = "one page of a longer list, not the whole of it"

    /// Files a refusal of the newest snapshot of `kind` that the read itself does not carry: a
    /// kind folder the picker cannot use, or a file that is not a list of rows. `reason` is fixed
    /// English words, as `Failure.refusalReason` is. True when the kind had no refusal yet.
    @discardableResult
    static func noteOtherRefusal(kind: String, reason: String) -> Bool {
        let name = kind.replacingOccurrences(of: "_", with: "-")
        // Any other cause (a link, a folder not used, a file dated ahead) is not about the rows.
        let aboutTheRows = reason == notAListReason || reason == unexpectedShapeReason
        let reason = aboutTheRows && reads.onePageKinds.withLock { $0.contains(name) }
            ? onePageReason : reason
        return reads.otherRefusals.withLock {
            let isNew = $0[name] == nil
            $0[name] = OtherRefusal(kind: name, reason: reason)
            return isNew
        }
    }

    /// Every kind refused for another reason since `resetSizeRefusals`, by kind name.
    static var allOtherRefusals: [OtherRefusal] {
        reads.otherRefusals.withLock { $0.values.sorted { $0.kind < $1.kind } }
    }

    /// Every kind refused for size since `resetSizeRefusals`, by kind name.
    static var allSizeRefusals: [SizeRefusal] {
        reads.sizeRefusals.withLock { $0.values.sorted { $0.kind < $1.kind } }
    }

    /// The refusal for any of `names` (`_` and `-` are one spelling), if one was recorded.
    static func sizeRefusal(forAnyOf names: [String]) -> SizeRefusal? {
        let wanted = Set(names.map { $0.replacingOccurrences(of: "_", with: "-") })
        return allSizeRefusals.first { wanted.contains($0.kind) }
    }

    /// Why a snapshot of any of `names` was left out, for a skip line: the size refusal's
    /// sentence, else the other refusal recorded for it. nil when none was refused, so the
    /// caller says no snapshot was found.
    static func refusalSentence(forAnyOf names: [String]) -> String? {
        if let size = sizeRefusal(forAnyOf: names) { return size.sentence }
        let wanted = Set(names.map { $0.replacingOccurrences(of: "_", with: "-") })
        return allOtherRefusals.first { wanted.contains($0.kind) }?.sentence
    }

    /// Every refusal recorded since `resetSizeRefusals` as one clause, for the error of a run that
    /// found nothing to read. nil when no snapshot was refused.
    static var refusalSummary: String? {
        let sentences = allSizeRefusals.map(\.sentence) + allOtherRefusals.map(\.sentence)
        return sentences.isEmpty ? nil : sentences.joined(separator: "; ")
    }

    /// A report calls this when it starts, so it answers for its own reads only.
    static func resetSizeRefusals() {
        reads.sizeRefusals.withLock { $0.removeAll() }
        reads.otherRefusals.withLock { $0.removeAll() }
        reads.skippedFolders.withLock { $0.removeAll() }
        reads.partialReads.withLock { $0.removeAll() }
        reads.onePageKinds.withLock { $0.removeAll() }
    }

    /// `readLogged` for the newest snapshot of the kind `names` that a loader picked (a tab, or
    /// one of the report's inputs). A refusal is recorded under a spelling of `names`, so the
    /// tab's skip line and the run log can say why it was left out: the spelling the file's name
    /// carries, else the folder it sits in (any `*.json` in a kind folder can be the newest),
    /// else the first. The kind is the loader's own word, never a stem a peer chose. Only a read of
    /// the picked newest file calls this (the tab and report loaders, and `loadLatestSnapshot`,
    /// which the Overview, the score and the collect also read through): a read of any other
    /// file, or of an older snapshot, records nothing under a loader's kind.
    static func readNewestSnapshotLogged(
        _ url: URL, kind names: [String], inside root: URL
    ) -> Data? {
        try? readNewestSnapshotResult(url, kind: names, inside: root).get()
    }

    /// Test hook: runs after a snapshot read succeeds.
    @TaskLocal static var afterSnapshotRead: @Sendable (URL) -> Void = { _ in }

    /// `readNewestSnapshotLogged` that keeps the failure, for the loader that throws it
    /// (`ReportEngine.loadLatestSnapshot`).
    static func readNewestSnapshotResult(
        _ url: URL, kind names: [String], inside root: URL
    ) -> Result<Data, Failure> {
        let kind = loaderKind(of: url, among: names)
        let result = readLoggedResult(url, inside: root, sizeKind: kind)
        if case .success = result { afterSnapshotRead(url) }
        if case .failure(let failure) = result,
           failure != .tooLarge, failure != .unreadable(ENOENT), let kind {
            reads.otherRefusals.withLock {
                $0[kind] = OtherRefusal(kind: kind, reason: failure.refusalReason)
            }
        }
        if let kind {
            let onePage = (try? result.get())?.isOnePageOfALongerList ?? false
            reads.onePageKinds.withLock {
                if onePage { $0.insert(kind) } else { $0.remove(kind) }
            }
        }
        return result
    }

    /// The spelling of `names` a loader's snapshot is filed under; nil when the loader named none.
    private static func loaderKind(of url: URL, among names: [String]) -> String? {
        let spellings = names.map { $0.replacingOccurrences(of: "_", with: "-") }
        let folder = url.deletingLastPathComponent().lastPathComponent
            .replacingOccurrences(of: "_", with: "-")
        return [snapshotKind(of: url), folder].first { spellings.contains($0) } ?? spellings.first
    }

    /// The kind a snapshot file belongs to, from its own name (`<kind>_<stamp>.json`), since a
    /// flat file sits in the data folder, not in a folder of its kind; a name with no stamp falls
    /// back to the folder. A peer's text reaches a log line from here: control characters and
    /// line breaks come out, as they do from the file name in the line `readLoggedResult` logs.
    /// So does a `:`: the kept Needs attention item drops a name with one
    /// (`ReportEngine.kindNames`), and would clear while the file was still refused.
    private static func snapshotKind(of url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        let text: String
        if PatchReleaseDateService.snapshotStamp(of: url) != nil,
           let written = PatchReleaseDateService.fileStampText(of: url),
           stem.hasSuffix("_" + written) {
            text = String(stem.dropLast(written.count + 1))
        } else {
            text = url.deletingLastPathComponent().lastPathComponent
        }
        return ConfigSchema.displayText(text).replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    private static func noteSizeRefusal(_ url: URL, limit: Int, kind named: String?) {
        let kind = named ?? snapshotKind(of: url)
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size]
            as? NSNumber)?.intValue ?? limit
        let refusal = SizeRefusal(
            kind: kind, megabytes: bytes / 1_048_576, limitMegabytes: limit / 1_048_576)
        reads.sizeRefusals.withLock { $0[kind] = refusal }
    }

    /// The read limit for a snapshot of `kind` (`_` and `-` are one spelling).
    static func limit(forKind kind: String) -> Int {
        inventoryKinds.contains(kind.replacingOccurrences(of: "_", with: "-"))
            ? inventoryLimit : snapshotLimit
    }

    /// The read limit for the snapshot file `url`, from its kind: the folder it sits in, else
    /// the flat `<kind>-<stamp>` file name.
    static func limit(for url: URL) -> Int {
        let folder = url.deletingLastPathComponent().lastPathComponent
        let name = url.lastPathComponent.replacingOccurrences(of: "_", with: "-")
        let isInventory = limit(forKind: folder) == inventoryLimit
            || inventoryKinds.contains { name.hasPrefix($0 + "-") }
        return isInventory ? inventoryLimit : snapshotLimit
    }

    /// A handle on the regular file at `url` for a reader that seeks or streams: opened
    /// non-blocking (a FIFO cannot hang the open), a link or a second hard link refused, the
    /// type checked on the descriptor. The handle closes when released.
    static func openChecked(_ url: URL) throws -> FileHandle {
        let descriptor = try openRegular(url, followSymlinks: false, inside: nil)
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// A refusal of `copy` that is not about reading the source (`Failure` is that side).
    enum CopyFailure: LocalizedError, Equatable {
        /// The source's size or modification time moved while it was copied, or it ended early.
        case changedWhileCopying
        /// The new file could not be created or written with this errno (EEXIST: name taken).
        case cannotWrite(Int32)

        var errorDescription: String? {
            switch self {
            case .changedWhileCopying: "changed while it was being copied"
            case .cannotWrite(let code): "could not be written: \(String(cString: strerror(code)))"
            }
        }
    }

    /// Runs once the source is open, before it is read; a test changes the file here.
    @TaskLocal static var afterCopyOpen: @Sendable () -> Void = {}

    /// The regular file at `source` copied to a new file at `destination`, which must not exist
    /// and is created 0600 with no extended attributes. `source` is opened as `read(inside:)`
    /// opens it: a link at any component below `root` and a second hard link are refused. Exactly
    /// the size `fstat` gave at open is copied, and a source whose size or modification time moved
    /// meanwhile is refused; the copy takes the source's modification time, which readers that
    /// rank files by age depend on. `keepingMode` also gives the copy the source's permission
    /// bits, read from the open source and set on the open copy, never by path. A failed copy
    /// leaves no `destination`.
    static func copy(
        from source: URL, to destination: URL, inside root: URL, keepingMode: Bool = false
    ) throws {
        try copyFile(
            from: source, inside: root, keepingMode: keepingMode,
            create: {
                open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            },
            remove: { unlink(destination.path) })
    }

    /// As `copy(from:to:inside:)`, but the new file is `name` in the folder open as `folder`, made
    /// with `openat`: swapping the folder's path for a link after it was opened cannot send the
    /// copy elsewhere. `name` is one path component.
    static func copy(
        from source: URL, toName name: String, inFolder folder: Int32, inside root: URL,
        keepingMode: Bool = false
    ) throws {
        guard !name.isEmpty, !name.contains("/") else { throw CopyFailure.cannotWrite(EINVAL) }
        try copyFile(
            from: source, inside: root, keepingMode: keepingMode,
            create: {
                openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            },
            remove: { unlinkat(folder, name, 0) })
    }

    private static func copyFile(
        from source: URL, inside root: URL, keepingMode: Bool,
        create: () -> Int32, remove: () -> Int32
    ) throws {
        let input = try openRegular(source, followSymlinks: false, inside: root)
        defer { close(input) }
        var before = stat()
        guard fstat(input, &before) == 0 else { throw Failure.unreadable(errno) }
        afterCopyOpen()
        let output = create()
        guard output >= 0 else { throw CopyFailure.cannotWrite(errno) }
        var finished = false
        var closed = false
        defer {
            if !closed { close(output) }
            if !finished { _ = remove() }
        }
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        var remaining = Int(max(before.st_size, 0))
        while remaining > 0 {
            let count = Darwin.read(input, &buffer, min(remaining, buffer.count))
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Failure.unreadable(errno) }
            // Zero before the opened size is reached: the file shrank under the copy.
            guard count > 0 else { throw CopyFailure.changedWhileCopying }
            try writeAll(output, buffer, count: count)
            remaining -= count
        }
        var after = stat()
        // The change time is checked too: a writer can put the modification time back, not this.
        guard fstat(input, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
        else { throw CopyFailure.changedWhileCopying }
        if keepingMode, fchmod(output, before.st_mode & 0o777) != 0 {
            throw CopyFailure.cannotWrite(errno)
        }
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), before.st_mtimespec]
        guard futimens(output, &times) == 0 else { throw CopyFailure.cannotWrite(errno) }
        // A share can report a failed write only at close.
        closed = true
        guard close(output) == 0 else { throw CopyFailure.cannotWrite(errno) }
        finished = true
    }

    private static func writeAll(_ descriptor: Int32, _ bytes: [UInt8], count: Int) throws {
        var written = 0
        while written < count {
            let n = bytes.withUnsafeBytes { raw in
                raw.baseAddress.map {
                    Darwin.write(descriptor, $0 + written, count - written)
                } ?? -1
            }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw CopyFailure.cannotWrite(n < 0 ? errno : EIO) }
            written += n
        }
    }

    /// SHA-256 of the regular file at `url`, hashed in 1 MB chunks through `openChecked`, so
    /// a workbook of any size is neither held in memory nor read twice. Exactly the size
    /// `fstat` gave at open is hashed, so a file a peer keeps growing cannot stretch the read.
    /// Nil when unreadable or shorter than that size.
    static func sha256Hex(_ url: URL) -> String? {
        fingerprint(url)?.sha256
    }

    /// `sha256Hex` with the size it hashed. With `root`, a link anywhere below it is refused, as
    /// `read(inside:)` does, so a run manifest lists only files that are in its folder.
    static func fingerprint(_ url: URL, inside root: URL? = nil) -> (sha256: String, size: Int)? {
        guard let descriptor = try? openRegular(url, followSymlinks: false, inside: root)
        else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return nil }
        let size = Int(max(info.st_size, 0))
        return digest(handle, size: size).map { ($0, size) }
    }

    /// The SHA-256 of the first `size` bytes of `handle`; nil when they cannot all be read.
    private static func digest(_ handle: FileHandle, size: Int) -> String? {
        var remaining = size
        var hasher = SHA256()
        while remaining > 0 {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: min(remaining, 1_048_576)) } catch {
                return nil
            }
            // nil or empty before the size is reached: the file shrank under the read.
            guard let chunk, !chunk.isEmpty else { return nil }
            hasher.update(data: chunk)
            remaining -= chunk.count
        }
        return hasher.finalize().hexString
    }

    /// The one reader of a snapshot, summary, cache or log file the picker chose: `read` refusing a
    /// link or a second hard link, or nil. A missing file is nil with no line; a file over
    /// `limit`, not a regular file or otherwise unreadable is logged by name, so a file left
    /// unread is never silent. Callers read nil as "not read", never as an empty snapshot. The
    /// limit defaults to the file's kind (`limit(for:)`). `root` is the folder the caller holds
    /// (a data folder), as the caller holds it: `read(inside:)` follows its own links, then
    /// refuses a link at any component below it, so a kind folder that is a link is refused.
    ///
    /// `record` is whether a file over the limit is also filed as its kind's size refusal, which
    /// a screen or report reads as "the current snapshot was left out". It is true for the file
    /// a caller reads as the kind's newest. A walker over dated files passes `url == newest`, or
    /// false where its surface has another reader of the newest: the refusal is still logged by
    /// file name (which carries its day), but the kind is not refused because an older day was
    /// too large when a newer one was read.
    static func readLogged(
        _ url: URL, limit: Int? = nil, inside root: URL? = nil,
        category: AppLogger.Category = .collect, record: Bool = true
    ) -> Data? {
        try? readLoggedResult(
            url, limit: limit, inside: root, category: category, record: record).get()
    }

    /// `readLogged` that keeps the failure, for a caller that must tell a refusal that will
    /// repeat (`tooLarge`) from one a later read may not (a read error, a missing file).
    static func readLoggedResult(
        _ url: URL, limit: Int? = nil, inside root: URL? = nil,
        category: AppLogger.Category = .collect, sizeKind: String? = nil, record: Bool = true
    ) -> Result<Data, Failure> {
        let limit = limit ?? Self.limit(for: url)
        do {
            return .success(try read(url, limit: limit, followSymlinks: false, inside: root))
        } catch let failure as Failure {
            // EMLINK is logged by the open itself.
            if failure == .unreadable(ENOENT) || failure == .unreadable(EMLINK) {
                return .failure(failure)
            }
            if failure == .tooLarge, record { noteSizeRefusal(url, limit: limit, kind: sizeKind) }
            let name = ConfigSchema.displayText(url.lastPathComponent)
            let detail = failure == .tooLarge
                ? "over \(limit / 1_048_576) MB" : failure.englishDescription
            AppLogger.event(category, .error, "\(name) not read: \(detail)")
            return .failure(failure)
        } catch {
            return .failure(.unreadable(EIO))
        }
    }

    /// `readLogged` for a snapshot at `<data folder>/<kind>/<file>`, with the data folder as the
    /// root: a kind folder a peer replaced with a link is refused, not followed.
    static func readSnapshotLogged(
        _ url: URL, limit: Int? = nil, category: AppLogger.Category = .collect,
        record: Bool = true
    ) -> Data? {
        let dataFolder = url.deletingLastPathComponent().deletingLastPathComponent()
        return readLogged(url, limit: limit, inside: dataFolder, category: category, record: record)
    }

    /// Largest cached single-device record.
    static let deviceDetailLimit = 16 * 1024 * 1024

    /// Largest workspace state file worth reading (day markers, the alert ledger, `state/`):
    /// each is a line or a small JSON document, so anything bigger is corrupt or planted.
    static let stateFileLimit = 64 * 1024

    /// A state file in a folder another Mac can write, or nil when it is absent, a link, not a
    /// regular file or over `limit`; callers read nil as "no record" (#207 M2).
    static func stateData(
        _ url: URL, limit: Int = stateFileLimit, inside root: URL? = nil
    ) -> Data? {
        try? read(url, limit: limit, followSymlinks: false, inside: root)
    }

    /// `stateData` as UTF-8 text.
    static func stateText(
        _ url: URL, limit: Int = stateFileLimit, inside root: URL? = nil
    ) -> String? {
        stateData(url, limit: limit, inside: root).flatMap { String(data: $0, encoding: .utf8) }
    }
}

extension Sequence where Element == UInt8 {
    /// Lowercase hex, two digits a byte: how a SHA-256 or fingerprint is written and compared.
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
