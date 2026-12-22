import Foundation

/// Runs `body` with stdout and stderr both pointed at one file, and returns what it wrote in the
/// order it wrote it. For a test that drives a `check` entry point (`runCheck`), which prints to
/// the process's own streams.
func capturingStandardStreams(_ body: () throws -> Void) throws -> String {
    let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("streams-\(UUID().uuidString).txt")
    FileManager.default.createFile(atPath: file.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: file) }
    let handle = try FileHandle(forWritingTo: file)
    fflush(stdout)
    fflush(stderr)
    let savedOut = dup(1), savedErr = dup(2)
    dup2(handle.fileDescriptor, 1)
    dup2(handle.fileDescriptor, 2)
    defer {
        fflush(stdout)
        fflush(stderr)
        dup2(savedOut, 1)
        dup2(savedErr, 2)
        close(savedOut)
        close(savedErr)
    }
    try body()
    fflush(stdout)
    fflush(stderr)
    try handle.close()
    return try String(contentsOf: file, encoding: .utf8)
}
