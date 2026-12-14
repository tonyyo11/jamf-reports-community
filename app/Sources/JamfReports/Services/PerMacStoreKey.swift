import CryptoKit
import Foundation

/// The name of one data folder's per-Mac stores in Application Support: the SHA-256 of the
/// folder's resolved path, in hex. A link to the folder and the folder itself share a key.
enum PerMacStoreKey {
    static func forDataDir(_ dataDir: URL) -> String {
        let path = dataDir.resolvingSymlinksInPath().standardizedFileURL.path
        return SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
