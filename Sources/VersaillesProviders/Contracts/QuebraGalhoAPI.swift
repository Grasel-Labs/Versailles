import Foundation
import VersaillesCore

package enum QuebraGalhoAPI {
    package static let host = "api.quebragalho.dev"
    /// Where a person signs in, and where the app asks for a key and gives it back.
    package static let loginHost = "app.quebragalho.dev"
    package static let userAgent = "versailles/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? version(beside: Bundle.main.executableURL) ?? "dev")
    fileprivate static let rejection = "QuebraGalho: reconnect"

    /// Where the app has no Info.plist, its version is in a file beside the program.
    package static func version(beside program: URL?) -> String? {
        guard let file = program?.deletingLastPathComponent().appendingPathComponent("version.txt"),
              let text = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-+".contains($0)) }) else { return nil }
        return text
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var refusedKeys: Set<Secret> = []

    /// The service said this key is over. It is not sent again until a test shows that it works.
    package static func isRefused(_ key: Secret?) -> Bool { lock.withLock { key.map(refusedKeys.contains) ?? false } }
    package static func refuse(_ key: Secret?) { lock.withLock { if let key { refusedKeys.insert(key) } } }
    package static func accept(_ key: Secret?) { lock.withLock { if let key { refusedKeys.remove(key) } } }

    static func check(_ key: Secret?, for url: URL) throws {
        if url.host?.lowercased() == host, isRefused(key) { throw VersaillesError.http(status: 401, bodyPreview: rejection) }
    }

    package static func rejected(_ error: any Error) -> Bool {
        guard case .http(401, rejection)? = error as? VersaillesError else { return false }
        return true
    }
}

enum ProviderRefusal {
    static func explaining(_ error: any Error, from url: URL, key: Secret?) -> any Error {
        if url.host?.lowercased() == QuebraGalhoAPI.host, case .http(401, _)? = error as? VersaillesError {
            QuebraGalhoAPI.refuse(key)
            return VersaillesError.http(status: 401, bodyPreview: QuebraGalhoAPI.rejection)
        }
        return OpenCodeRefusal.explaining(error, from: url)
    }
}
