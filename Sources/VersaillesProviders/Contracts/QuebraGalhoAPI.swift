import Foundation
import VersaillesCore

package enum QuebraGalhoAPI {
    package static let host = "api.quebragalho.dev"
    package static let userAgent = "versailles/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
    fileprivate static let rejection = "QuebraGalho: reconnect"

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
