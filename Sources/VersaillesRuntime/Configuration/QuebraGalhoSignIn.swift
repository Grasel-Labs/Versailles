import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// The browser receives only the public approval link. The vault belongs to the service, independent of use.
public struct QuebraGalhoSignIn: Sendable {
    public struct Approval: Equatable, Sendable {
        public let code: String
        public let link: URL
        public var spokenCode: String { code.map(String.init).joined(separator: " ") }
    }

    public enum Failure: Error, Equatable {
        case offline, denied, expired, unavailable, storage, revokeManually

        public func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
            func say(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: preferredLanguages) }
            return switch self {
            case .denied: say("O QuebraGalho não autorizou o acesso.", "QuebraGalho denied access.")
            case .expired: say("O código venceu.", "The code expired.")
            case .offline: say("Sem conexão com o QuebraGalho.", "Can’t reach QuebraGalho.")
            case .unavailable: say("Não foi possível entrar no QuebraGalho.", "Couldn’t sign in to QuebraGalho.")
            case .storage: say("Não foi possível salvar a chave. Ela foi revogada.", "Couldn’t save the key. It was revoked.")
            case .revokeManually: say("Não foi possível salvar a chave. Revogue-a no painel do QuebraGalho.",
                                      "Couldn’t save the key. Revoke it in the QuebraGalho dashboard.")
            }
        }
    }

    private struct Discovery: Decodable {
        struct Endpoints: Decodable {
            struct Flow: Decodable {
                let code_url, token_url, verification_uri: URL
            }
            let device_flow: Flow
            let revoke_url: URL
        }
        let data: Endpoints
    }

    private struct Challenge: Decodable {
        let verification_uri, verification_uri_complete: URL
        let user_code, device_code: String
        let expires_in, interval: Int

        var approval: Approval? {
            guard QuebraGalhoSignIn.trusted(verification_uri), QuebraGalhoSignIn.trusted(verification_uri_complete),
                  !device_code.isEmpty, user_code != device_code, (1...32).contains(user_code.count),
                  user_code.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "-") }),
                  var components = URLComponents(url: verification_uri_complete, resolvingAgainstBaseURL: false),
                  components.queryItems == [URLQueryItem(name: "user_code", value: user_code)] else { return nil }
            components.query = nil
            guard components.url == verification_uri, verification_uri.query == nil,
                  !verification_uri.path.contains(device_code), !verification_uri.path.contains("qg-sk-") else { return nil }
            return Approval(code: user_code, link: verification_uri_complete)
        }
    }

    private struct Reply: Decodable {
        struct Key: Decodable { let name: String? }
        let error, access_token: String?
        let interval: Int?
        let api_key: Key?
    }

    struct Grant {
        let key: Secret
        let name: String
    }

    let secrets: any SecretStore
    private let transport: any HTTPTransport
    private let userAgent, device: String
    static let reference = SharedKeyService.quebraGalho.secretRef

    public init(secrets: any SecretStore, transport: any HTTPTransport, version: String, device: String) {
        self.secrets = secrets
        self.transport = transport
        userAgent = "versailles/" + version
        self.device = String(device.unicodeScalars.filter {
            !CharacterSet.controlCharacters.union(.newlines).contains($0)
        }.prefix(64))
    }

    private static func trusted(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == QuebraGalhoAPI.loginHost,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return url.fragment == nil
    }

    private func send(_ url: URL, fields: [String: String]? = nil, key: Secret? = nil,
                      timeout: Duration = .seconds(15)) async throws -> HTTPResponse {
        try Task.checkCancellation()
        guard Self.trusted(url) else { throw Failure.unavailable }
        var headers = ["User-Agent": userAgent, "Cache-Control": "no-store"]
        if let key { headers["Authorization"] = "Bearer " + key.reveal() }
        if fields != nil { headers["Content-Type"] = "application/json" }
        let body = try fields.map { try JSONEncoder().encode($0) }
        guard (body?.count ?? 0) <= 16_384 else { throw Failure.unavailable }
        let request = HTTPRequest(url: url, method: body == nil && key == nil ? "GET" : "POST",
                                  headers: headers, body: body, timeout: timeout)
        do { return try await transport.send(request) }
        catch {
            try Task.checkCancellation()
            throw HTTPRedirectPolicy.isRefusal(error) ? Failure.unavailable : .offline
        }
    }

    /// Nil for an answer that is not the expected one, or is far larger than any of them.
    private static func decode<T: Decodable>(_ type: T.Type, from response: HTTPResponse) -> T? {
        response.body.count > 65_536 ? nil : try? JSONDecoder().decode(type, from: response.body)
    }

    /// Whether `value` can go in a header as it is.
    private static func isPrintable(_ value: String) -> Bool {
        (1...4_096).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private func discover() async throws -> Discovery.Endpoints {
        guard let url = URL(string: "https://\(QuebraGalhoAPI.loginHost)/api/cli/v1/capabilities") else { throw Failure.unavailable }
        let response = try await send(url)
        guard response.statusCode == 200,
              let endpoints = Self.decode(Discovery.self, from: response)?.data,
              [endpoints.device_flow.code_url, endpoints.device_flow.token_url, endpoints.device_flow.verification_uri,
               endpoints.revoke_url].allSatisfy(Self.trusted) else { throw Failure.unavailable }
        return endpoints
    }

    @MainActor
    func signIn<C: Clock>(clock: C, present: (Approval) -> Void) async throws -> Grant where C.Duration == Duration {
        let endpoints = try await discover()
        let flow = endpoints.device_flow
        // A consumed grant gets a fresh code, never an unbounded sequence of browser windows.
        for _ in 0..<2 {
            let response = try await send(flow.code_url, fields: [
                "client_id": "versailles", "scope": "inference", "device_label": device,
            ])
            try Task.checkCancellation()
            guard response.statusCode == 200,
                  let challenge = Self.decode(Challenge.self, from: response),
                  let approval = challenge.approval,
                  challenge.interval > 0, challenge.expires_in > 0 else { throw Failure.unavailable }
            present(approval)
            guard let grant = try await poll(challenge, at: endpoints, clock: clock) else { continue }
            let before = try? await secrets.secret(for: Self.reference)
            do {
                try Task.checkCancellation()
                try await secrets.setSecret(grant.key, for: Self.reference)
                guard try await secrets.secret(for: Self.reference) == grant.key else { throw Failure.storage }
                try Task.checkCancellation()
                try await SecretOriginBinding.forgetOrigin(for: Self.reference, in: secrets)
                try Task.checkCancellation()
            } catch {
                // In a task of its own: this one may be cancelled, and the key would stay valid with nobody holding it.
                let cleaned = await Task {
                    let now = try? await secrets.secret(for: Self.reference)
                    if let before, now == nil || now == grant.key {
                        try? await secrets.setSecret(before, for: Self.reference)
                    } else if now == grant.key {
                        try? await secrets.removeSecret(for: Self.reference)
                        try? await SecretOriginBinding.forgetOrigin(for: Self.reference, in: secrets)
                    }
                    return await revoke(grant.key, at: endpoints.revoke_url)
                }.value
                throw cleaned ? Failure.storage : Failure.revokeManually
            }
            QuebraGalhoAPI.accept(grant.key)
            return grant
        }
        throw Failure.expired
    }

    private func poll<C: Clock>(_ code: Challenge, at endpoints: Discovery.Endpoints, clock: C) async throws -> Grant? where C.Duration == Duration {
        let deadline = clock.now.advanced(by: .seconds(min(600, code.expires_in)))
        var interval = min(code.interval, 600)
        var delay = interval
        while clock.now < deadline {
            try await clock.sleep(until: min(deadline, clock.now.advanced(by: .seconds(delay))), tolerance: nil)
            try Task.checkCancellation()
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { break }
            delay = interval
            let response: HTTPResponse
            do {
                // Cancelling does not cut this request: the service may already have issued the key, and it comes only once.
                response = try await Task {
                    try await send(endpoints.device_flow.token_url, fields: [
                        "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                        "device_code": code.device_code, "client_id": "versailles",
                    ], timeout: min(remaining, .seconds(15)))
                }.value
            } catch Failure.offline { continue }
            if response.statusCode == 429 {
                let retry = response.headers.first { $0.key.lowercased() == "retry-after" }?.value
                delay = max(interval, min(Int(retry ?? "") ?? interval, 600))
                continue
            }
            // A server that stumbles is like a network that drops: the approval may still come.
            if response.statusCode >= 500 { continue }
            let reply = Self.decode(Reply.self, from: response)
            switch (response.statusCode, reply?.error) {
            case (200, _):
                guard let reply, reply.error == nil, let value = reply.access_token, value.hasPrefix("qg-sk-"), value.count > 6,
                      Self.isPrintable(value) else {
                    // An answer the app cannot use may still carry a key that works, and nobody would hold it.
                    if let body = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
                       let stray = body["access_token"] as? String, Self.isPrintable(stray),
                       await !Task(operation: { await revoke(Secret(stray), at: endpoints.revoke_url) }).value { throw Failure.revokeManually }
                    throw Failure.unavailable
                }
                return Grant(key: Secret(value), name: shownName(reply.api_key?.name))
            case (400, "authorization_pending"): continue
            case (400, "slow_down"):
                interval = max(interval, min(60, reply?.interval ?? interval + 5))
                delay = interval
            case (400, "access_denied"): throw Failure.denied
            case (400, "expired_token"): throw Failure.expired
            case (400, "invalid_grant"): return nil
            default: throw Failure.unavailable
            }
        }
        throw Failure.expired
    }

    /// The service names a key after the device, with a number when there is another alike. Nothing else that comes in the
    /// answer is shown or kept.
    private func shownName(_ name: String?) -> String {
        let own = "Versailles · " + device
        guard let name, name.hasPrefix(own + " ") else { return own }
        let number = name.dropFirst(own.count + 1)
        return (1...3).contains(number.count) && number.allSatisfy { $0.isASCII && $0.isNumber } ? name : own
    }

    func catalog() async -> ModelListResult {
        await ProviderConnectionTester(secretStore: secrets, transport: transport, configuration: nil).catalog(for: .quebraGalho())
    }

    private func revoke(_ key: Secret, at url: URL) async -> Bool {
        guard let response = try? await send(url, key: key) else { return false }
        return response.statusCode == 204 || response.statusCode == 401
    }

    /// False means the local copy is gone but revocation still needs attention in the dashboard. A key that is not the one of
    /// this login is left alone.
    func signOut(isMine: @Sendable (Secret) -> Bool = { _ in true }) async throws -> Bool {
        do {
            guard let key = try await secrets.secret(for: Self.reference), isMine(key) else { return true }
            let endpoints = try? await discover()
            let confirmed = if let endpoints { await revoke(key, at: endpoints.revoke_url) } else { false }
            // What was built with this key before may still be around: it does not send it again.
            if confirmed { QuebraGalhoAPI.refuse(key) }
            // The option that existed before may have left the same key.
            for ref in SharedKeyService.quebraGalho.references.reversed() {
                if try await secrets.secret(for: ref) == key {
                    try await secrets.removeSecret(for: ref)
                    try await SecretOriginBinding.forgetOrigin(for: ref, in: secrets)
                }
                guard try await secrets.secret(for: ref) != key else { throw Failure.storage }
            }
            QuebraGalhoAPI.refuse(key)
            return confirmed
        } catch { throw Failure.storage }
    }
}
