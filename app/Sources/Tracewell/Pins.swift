import Foundation
import CryptoKit

/// Exact versions of everything Tracewell downloads, so every install gets the files that were tested.
/// To move to newer models or packages: update the environments, regenerate the lock files
/// (see README, "Updating pinned downloads"), test, then change these values.
enum Pins {
    /// Astral's uv, which installs Python and the packages. Checksum from the release's .sha256 file.
    static let uvVersion = "0.11.6"
    static let uvURL = URL(string: "https://github.com/astral-sh/uv/releases/download/0.11.6/uv-aarch64-apple-darwin.tar.gz")!
    static let uvSHA256 = "4b69a4e366ec38cd5f305707de95e12951181c448679a00dce2a78868dfc9f5b"
    /// uv installs this exact build of Python into Tracewell's own folder; the user's Pythons are never used.
    static let python = "3.12.11"

    /// Package list with a hash for every file, one per pack (Resources/locks/<pack>.txt).
    static func lockFile(_ p: Pack) -> URL? { Bundle.main.url(forResource: p.rawValue, withExtension: "txt", subdirectory: "locks") }

    /// Model files at a fixed Hugging Face commit, each with its size and SHA-256 (Resources/models.lock.json).
    struct Manifest: Decodable {
        let revision: String
        let files: [File]
        struct File: Decodable { let path: String; let size: Int64; let sha256: String }
        var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }
    static func manifest(_ p: Pack) -> Manifest? {
        guard let url = Bundle.main.url(forResource: "models.lock", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let all = try? JSONDecoder().decode([String: Manifest].self, from: data) else { return nil }
        return all[p.repo]
    }
}

/// SHA-256 of a file, read in 8 MB pieces so multi-gigabyte weights don't fill memory.
func sha256(of url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var hasher = SHA256()
    while let d = try h.read(upToCount: 8 << 20), !d.isEmpty { hasher.update(data: d) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// The same, off the main thread.
func sha256Async(of url: URL) async throws -> String {
    try await Task.detached(priority: .utility) { try sha256(of: url) }.value
}
