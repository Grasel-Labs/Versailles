import Foundation
import VersaillesCore

/// One raw credential record stored behind a split-credential backend.
package struct SplitCredentialRecord: Sendable, Equatable {
    package var bytes: [UInt8]
    package var comment: String?

    package init(bytes: [UInt8], comment: String? = nil) {
        self.bytes = bytes
        self.comment = comment
    }
}

/// Platform primitive operations used by `SplitCredentialStorage`.
package protocol SplitCredentialBackend {
    func read(_ name: String) throws -> SplitCredentialRecord?
    func write(_ bytes: [UInt8], to name: String, comment: String?) throws
    func delete(_ name: String) throws
    func listPieces(of target: String) throws -> [String]
    func newStamp() -> String
    func withLock<T>(_ body: () throws -> T) throws -> T
}

/// Pure chunking, sweeping, and deletion logic for credential stores that split long secrets
/// across multiple entries (`<target>` plus `<target>#<stamp>.<n>`).
///
/// The main entry is written last and deleted last so readers see either the old or the new
/// secret whole. Callers must provide a cross-process lock in `SplitCredentialBackend.withLock`
/// to prevent another process from writing between `listPieces` and `delete`. In addition,
/// `set` and `remove` re-read `<target>` before sweeping so an external writer that bypasses
/// the lock cannot have its active pieces deleted.
package enum SplitCredentialStorage {
    /// `CRED_MAX_CREDENTIAL_BLOB_SIZE` on Windows.
    package static let pieceBytes = 2560
    package static let splitMark = "versailles-pieces "

    /// Whether `name` is a generated piece entry of `target` (`<target>#<uuid>.<index>`).
    package static func isPiece(_ name: String, of target: String) -> Bool {
        let prefix = target + "#"
        guard name.hasPrefix(prefix) else { return false }
        let parts = name.dropFirst(prefix.count).split(separator: ".")
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && Int(parts[1]) != nil
    }

    /// The names of the further pieces that the comment of `target` speaks of.
    package static func pieces(of target: String, comment: String?) -> [String] {
        guard let comment, comment.hasPrefix(splitMark) else { return [] }
        let said = comment.dropFirst(splitMark.count).split(separator: " ")
        // Far more than any secret here needs; a damaged number must not make a long loop.
        guard said.count == 2, let count = Int(said[1]), (2...64).contains(count) else { return [] }
        return (1..<count).map { "\(target)#\(said[0]).\($0)" }
    }

    package static func read(target: String, using backend: some SplitCredentialBackend) throws -> Secret? {
        try backend.withLock {
            guard let main = try backend.read(target) else { return nil }
            var bytes = main.bytes
            for name in pieces(of: target, comment: main.comment) {
                // A piece that is gone leaves nothing usable: the same as none saved.
                guard let piece = try backend.read(name) else { return nil }
                bytes += piece.bytes
            }
            guard let text = String(bytes: bytes, encoding: .utf8), !text.isEmpty else { return nil }
            return Secret(text)
        }
    }

    package static func set(_ secret: Secret, target: String, using backend: some SplitCredentialBackend) throws {
        let utf8 = Array(secret.reveal().utf8)
        let parts = stride(from: 0, to: max(utf8.count, 1), by: pieceBytes).map {
            Array(utf8[$0..<min($0 + pieceBytes, utf8.count)])
        }
        try backend.withLock {
            var comment: String?
            var names: [String] = []
            if parts.count > 1 {
                let stamp = backend.newStamp()
                comment = "\(splitMark)\(stamp) \(parts.count)"
                names = pieces(of: target, comment: comment)
            }
            do {
                for (name, part) in zip(names, parts.dropFirst()) {
                    try backend.write(part, to: name, comment: nil)
                }
                try backend.write(parts[0], to: target, comment: comment)
            } catch {
                names.forEach { try? backend.delete($0) }
                throw error
            }
            // Re-read the main entry before sweeping: on a transient read error, leave pieces for the next write.
            let current: SplitCredentialRecord?
            do { current = try backend.read(target) } catch { return }
            guard let current else {
                // Removed right after our write: clean only our own staged pieces.
                names.forEach { try? backend.delete($0) }
                return
            }
            let live = Set(pieces(of: target, comment: current.comment))
            if current.comment == comment {
                for name in (try? backend.listPieces(of: target)) ?? [] where !live.contains(name) {
                    try? backend.delete(name)
                }
            } else {
                // Another writer replaced `target`; preserve its active pieces and only drop our own superseded ones.
                for name in names where !live.contains(name) {
                    try? backend.delete(name)
                }
            }
        }
    }

    package static func remove(target: String, using backend: some SplitCredentialBackend) throws {
        try backend.withLock {
            // The pieces first and the main credential last: cut short, the secret still shows as saved and is removed
            // again. It goes on past one that the store refuses, to leave as little as it can, and then says so.
            var refusal: (any Error)?
            var names: [String] = []
            do { names = try backend.listPieces(of: target) } catch { refusal = error }
            for name in names + [target] {
                do { try backend.delete(name) } catch { refusal = refusal ?? error }
            }
            if let refusal { throw refusal }
            // Sweep pieces staged before `target` was deleted only while `target` stays absent.
            do {
                guard try backend.read(target) == nil else { return }
            } catch {
                return
            }
            let deleted = Set(names)
            for name in (try? backend.listPieces(of: target)) ?? [] where !deleted.contains(name) {
                do { try backend.delete(name) } catch { refusal = refusal ?? error }
            }
            if let refusal { throw refusal }
        }
    }
}
