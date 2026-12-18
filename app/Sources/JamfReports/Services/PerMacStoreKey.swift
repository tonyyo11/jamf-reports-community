import CryptoKit
import Foundation

/// The name of one data folder's per-Mac stores in Application Support: the SHA-256 of the
/// folder's resolved path, in hex. A link to the folder and the folder itself share a key.
enum PerMacStoreKey {
    static func forDataDir(_ dataDir: URL) -> String {
        SHA256.hash(data: Data(resolvedPath(dataDir).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// The key's input, for a record that names the folder it was made for.
    static func resolvedPath(_ dataDir: URL) -> String {
        dataDir.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
