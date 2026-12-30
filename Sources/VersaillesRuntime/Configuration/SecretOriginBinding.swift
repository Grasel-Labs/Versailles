import Foundation
import VersaillesCore
import VersaillesPlatform

/// The origin a saved provider key belongs to: scheme, host and port.
public struct SecretOrigin: Hashable, Codable, Sendable {
    public var scheme: String
    public var host: String
    public var port: Int?

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), !scheme.isEmpty,
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = host
        let port = components.port
        self.port = (scheme == "https" && port == 443) || (scheme == "http" && port == 80) ? nil : port
    }

    public init?(serialized: String) {
        guard let data = serialized.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              !decoded.scheme.isEmpty, !decoded.host.isEmpty else { return nil }
        self = decoded
    }

    public var serialized: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

public enum SecretOriginProblem: Error, Hashable, Sendable {
    case boundToAnotherAddress
}

/// Binds each saved provider key to the origins it was saved for, inside the same secret store.
public enum SecretOriginBinding {
    /// The saved key was typed for another address; it must not be sent there.
    public static let mismatchMessage = mismatch()
    public static func mismatch(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("A chave salva é de outro endereço. Digite a chave de novo.",
                "The saved key belongs to another address. Enter the key again.",
                preferredLanguages: preferredLanguages)
    }

    static func originRef(for ref: SecretRef) -> SecretRef {
        SecretRef(name: "origin/\(ref.name)")
    }

    static func origin(for entry: ConfiguredProvider) -> SecretOrigin? {
        // Local servers have no remote destination to protect.
        guard !entry.isLoopbackBaseURL, let baseURL = entry.baseURL,
              let normalized = ConfigurationValidator.normalizeBaseURL(baseURL) else { return nil }
        return SecretOrigin(url: normalized)
    }

    static func originsByRef(in configuration: ProvidersConfiguration) -> [SecretRef: Set<SecretOrigin>] {
        var result: [SecretRef: Set<SecretOrigin>] = [:]
        for entry in configuration.providers {
            guard let ref = entry.secretRef, let origin = origin(for: entry) else { continue }
            result[ref, default: []].insert(origin)
        }
        return result
    }

    private static func encode(_ origins: Set<SecretOrigin>) -> String {
        let ordered = origins.sorted { lhs, rhs in
            if lhs.scheme != rhs.scheme { return lhs.scheme < rhs.scheme }
            if lhs.host != rhs.host { return lhs.host < rhs.host }
            return (lhs.port ?? -1) < (rhs.port ?? -1)
        }
        guard let data = try? JSONEncoder().encode(ordered) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decode(_ text: String) -> Set<SecretOrigin>? {
        guard let data = text.data(using: .utf8) else { return nil }
        if let list = try? JSONDecoder().decode([SecretOrigin].self, from: data) {
            return Set(list)
        }
        if let single = try? JSONDecoder().decode(SecretOrigin.self, from: data) {
            return [single]
        }
        return nil
    }

    static func storedOrigins(for ref: SecretRef, in store: any SecretStore) async throws -> Set<SecretOrigin>? {
        guard let saved = try await store.secret(for: originRef(for: ref)), !saved.reveal().isEmpty else { return nil }
        guard let origins = decode(saved.reveal()) else {
            throw SecretOriginProblem.boundToAnotherAddress
        }
        return origins
    }

    /// The single saved origin, when there is exactly one: kept for callers that inspect an annotation.
    static func storedOrigin(for ref: SecretRef, in store: any SecretStore) async throws -> SecretOrigin? {
        guard let origins = try await storedOrigins(for: ref, in: store) else { return nil }
        return origins.count == 1 ? origins.first : nil
    }

    static func bind(_ origins: Set<SecretOrigin>, to ref: SecretRef, in store: any SecretStore) async throws {
        if origins.isEmpty {
            try await forgetOrigin(for: ref, in: store)
            return
        }
        try await store.setSecret(Secret(encode(origins)), for: originRef(for: ref))
    }

    static func bind(_ origin: SecretOrigin, to ref: SecretRef, in store: any SecretStore) async throws {
        try await bind([origin], to: ref, in: store)
    }

    /// Removes the origin annotation together with the key it belonged to.
    public static func forgetOrigin(for ref: SecretRef, in store: any SecretStore) async throws {
        try await store.removeSecret(for: originRef(for: ref))
    }

    /// Reads the key only when its saved origins include the entry's origin. A key saved before
    /// origins were recorded is annotated with the allowed origins and keeps working.
    public static func resolveSecret(
        for entry: ConfiguredProvider,
        adopting allowed: Set<SecretOrigin>? = nil,
        in store: any SecretStore
    ) async throws -> Secret? {
        guard let ref = entry.secretRef else { return nil }
        let secret = try await store.secret(for: ref)
        guard let secret, !secret.reveal().isEmpty else { return secret }
        guard let origin = origin(for: entry) else { return secret }
        if let saved = try await storedOrigins(for: ref, in: store) {
            guard saved.contains(origin) else { throw SecretOriginProblem.boundToAnotherAddress }
            return secret
        }
        let adopt = (allowed ?? []).union([origin])
        // A store that refuses the annotation (draft or environment key) still lets its key work.
        try? await bind(adopt, to: ref, in: store)
        return secret
    }

    /// An old key with no annotation takes every origin of the configuration that uses its reference.
    public static func adopt(configuration: ProvidersConfiguration, in store: any SecretStore) async {
        for (ref, origins) in originsByRef(in: configuration) {
            do {
                guard let key = try await store.secret(for: ref), !key.reveal().isEmpty else { continue }
                guard try await storedOrigins(for: ref, in: store) == nil else { continue }
                try? await bind(origins, to: ref, in: store)
            } catch {
                continue
            }
        }
    }

    /// A key typed in the app allows every origin that uses its reference at that moment.
    public static func bindKey(
        refs: Set<SecretRef>,
        in configuration: ProvidersConfiguration,
        using store: any SecretStore
    ) async {
        let originsByRef = originsByRef(in: configuration)
        for ref in refs {
            guard let origins = originsByRef[ref], !origins.isEmpty else { continue }
            do {
                guard let key = try await store.secret(for: ref), !key.reveal().isEmpty else { continue }
                try? await bind(origins, to: ref, in: store)
            } catch {
                continue
            }
        }
    }

    private static func entryKey(_ entry: ConfiguredProvider) -> String {
        "\(entry.effectiveKind.rawValue):\(entry.id.rawValue)"
    }

    /// Updates only the annotations of entries whose address the person changed in this save.
    /// A new entry never adopts an existing key by itself, and an unchanged entry keeps its annotation.
    public static func updateBindings(
        from previous: ProvidersConfiguration?,
        to configuration: ProvidersConfiguration,
        using store: any SecretStore
    ) async {
        let previousProviders = previous?.providers ?? []
        var beforeByKey: [String: ConfiguredProvider] = [:]
        for entry in previousProviders { beforeByKey[entryKey(entry)] = entry }
        let previousOrigins = previous.map(originsByRef(in:)) ?? [:]
        let currentOrigins = originsByRef(in: configuration)

        var changedRefs: Set<SecretRef> = []
        for entry in configuration.providers {
            guard let ref = entry.secretRef, let old = beforeByKey[entryKey(entry)],
                  old.secretRef == ref else { continue }
            if origin(for: old) != origin(for: entry) { changedRefs.insert(ref) }
        }

        for ref in changedRefs {
            let usedNow = currentOrigins[ref] ?? []
            do {
                guard let key = try await store.secret(for: ref), !key.reveal().isEmpty else { continue }
                let saved = try await storedOrigins(for: ref, in: store)
                let baseline = saved ?? previousOrigins[ref] ?? []
                var origins = baseline.filter { usedNow.contains($0) }
                for entry in configuration.providers where entry.secretRef == ref {
                    guard let old = beforeByKey[entryKey(entry)], origin(for: old) != origin(for: entry),
                          let new = origin(for: entry) else { continue }
                    origins.insert(new)
                }
                if origins.isEmpty {
                    try? await forgetOrigin(for: ref, in: store)
                } else {
                    try? await bind(origins, to: ref, in: store)
                }
            } catch {
                continue
            }
        }
    }
}
