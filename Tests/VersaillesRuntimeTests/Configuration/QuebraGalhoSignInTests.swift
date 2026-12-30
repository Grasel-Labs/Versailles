import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private actor DeviceServer: HTTPTransport {
    private(set) var requests: [HTTPRequest] = []
    var queue: [HTTPResponse?]
    let answering: @Sendable (HTTPRequest) async -> Void
    init(_ queue: [HTTPResponse?], answering: @escaping @Sendable (HTTPRequest) async -> Void = { _ in }) {
        self.queue = queue
        self.answering = answering
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        await answering(request)
        // As the real one: a cancelled request loses its answer.
        try Task.checkCancellation()
        guard !queue.isEmpty else { throw URLError(.badServerResponse) }
        guard let response = queue.removeFirst() else { throw URLError(.notConnectedToInternet) }
        if response.statusCode == 0 { throw VersaillesError.network("The server tried to redirect to another origin; refused") }
        return response
    }

    nonisolated func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// A vault that refuses to write, to read, or neither.
private actor StubbornVault: SecretStore {
    private var kept: Secret?
    private let reads, writes: Bool
    init(_ kept: Secret? = nil, reads: Bool = true, writes: Bool = true) { (self.kept, self.reads, self.writes) = (kept, reads, writes) }

    func secret(for ref: SecretRef) throws -> Secret? {
        guard reads else { throw VersaillesError.unsupported("locked") }
        return kept
    }
    func setSecret(_ secret: Secret, for ref: SecretRef) throws {
        guard writes else { throw VersaillesError.unsupported("locked") }
        kept = secret
    }
    func removeSecret(for ref: SecretRef) throws {
        guard writes else { throw VersaillesError.unsupported("locked") }
        kept = nil
    }
}

@MainActor
struct QuebraGalhoSignInTests {
    private let vault = InMemorySecretStore()
    private let clock = RecordingClock()
    private let ref = SharedKeyService.quebraGalho.secretRef
    private let host = "https://app.quebragalho.dev"
    // Each test has its own: the app remembers which key was refused.
    private let issued = Secret("qg-sk-fake_" + UUID().uuidString)
    private var discovery: HTTPResponse {
        response(200, """
        {"data":{"device_flow":{"code_url":"\(host)/start","token_url":"\(host)/poll","verification_uri":"\(host)/confirm"},
        "revoke_url":"\(host)/revoke"}}
        """)
    }
    private var code: HTTPResponse {
        response(200, """
        {"device_code":"private-fixture","user_code":"TEST-ABCD","verification_uri":"\(host)/confirm",
        "verification_uri_complete":"\(host)/confirm?user_code=TEST-ABCD","interval":3,"expires_in":900}
        """)
    }
    private var success: HTTPResponse {
        response(200, """
        {"access_token":"\(issued.reveal())","api_key":{"name":"Versailles · Mac 2"},"api_base_url":"https://other.example"}
        """)
    }

    private func response(_ status: Int, _ body: String = "", retry: String? = nil) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: retry.map { ["retry-after": $0] } ?? [:], body: Data(body.utf8))
    }

    private func client(_ server: DeviceServer, store: (any SecretStore)? = nil, device: String = "Mac") -> QuebraGalhoSignIn {
        QuebraGalhoSignIn(secrets: store ?? vault, transport: server, version: "test", device: device)
    }

    @Test func waitAndRetryUntilApproval() async throws {
        let server = DeviceServer([
            discovery, code, response(400, #"{"error":"authorization_pending"}"#), nil,
            response(400, #"{"error":"slow_down","interval":12}"#),
            response(429, #"{"error":"slow_down"}"#, retry: "18"),
            response(429, #"{"error":"rate_limited"}"#, retry: "2"), success,
        ])
        var shown: [QuebraGalhoSignIn.Approval] = []
        let grant = try await client(server).signIn(clock: clock) { shown.append($0) }
        #expect(grant.name == "Versailles · Mac 2" && grant.key == issued)
        #expect(shown.map(\.code) == ["TEST-ABCD"])
        #expect(shown.first?.link.absoluteString == host + "/confirm?user_code=TEST-ABCD")
        #expect(try await vault.secret(for: ref) == issued)
        #expect(clock.sleeps == [3, 3, 3, 12, 18, 12].map { Duration.seconds($0) })
        let sent = await server.requests
        #expect(sent.first?.url.absoluteString == host + "/api/cli/v1/capabilities")
        #expect(sent.allSatisfy { $0.headers["User-Agent"] == "versailles/test" && $0.headers["Authorization"] == nil })
        let bodies = try sent.dropFirst().map { try JSONDecoder().decode([String: String].self, from: #require($0.body)) }
        #expect(bodies.first == ["client_id": "versailles", "device_label": "Mac", "scope": "inference"])
        #expect(bodies.last?["grant_type"] == "urn:ietf:params:oauth:grant-type:device_code")
        #expect(bodies.last?["device_code"] == "private-fixture")
        #expect(!String(reflecting: sent).contains("private-fixture"))
    }

    @Test func terminalFailuresNeverEchoTheResponse() async {
        for (status, value, expected) in [
            (400, "access_denied", QuebraGalhoSignIn.Failure.denied), (400, "expired_token", .expired),
            (401, "invalid_client", .unavailable), (400, "unexpected", .unavailable), (307, "moved", .unavailable),
        ] {
            let server = DeviceServer([discovery, code, response(status, """
            {"error":"\(value)","error_description":"private-fixture"}
            """)])
            await #expect(throws: expected) { try await client(server).signIn(clock: clock) { _ in } }
            #expect(await server.requests.count == 3)
        }
    }

    @Test func invalidGrantStartsAnotherCodeWithoutUsingTheOldOne() async throws {
        let server = DeviceServer([discovery, code, response(400, #"{"error":"invalid_grant"}"#), code, success])
        var attempts = 0
        _ = try await client(server).signIn(clock: clock) { _ in attempts += 1 }
        #expect(attempts == 2)
        #expect(await server.requests.map(\.url.path).suffix(4) == ["/start", "/poll", "/start", "/poll"])
    }

    @Test func tenMinutesEvenIfServiceOffersLonger() async {
        let server = DeviceServer([discovery, code, response(429, retry: "9999")])
        await #expect(throws: QuebraGalhoSignIn.Failure.expired) { try await client(server).signIn(clock: clock) { _ in } }
        #expect(clock.totalSlept == .seconds(600))
        #expect(await server.requests.count == 3)
    }

    @Test func invalidAddressesStopBeforeSendingOrOpeningAnything() async {
        for bad in ["http://app.quebragalho.dev", "https://quebragalho.dev", "https://login.quebragalho.dev", "https://notapp.quebragalho.dev",
                    "https://a.app.quebragalho.dev", "https://app.notquebragalho.dev", "https://app.quebragalho.dev.example",
                    "https://app.quebragalho.dev:8443", "https://a@app.quebragalho.dev"] {
            for index in [0, 1] {
                var replies = [discovery, code]
                replies[index].body = Data(String(decoding: replies[index].body, as: UTF8.self).replacingOccurrences(of: host, with: bad).utf8)
                let server = DeviceServer(replies)
                await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) {
                    try await client(server).signIn(clock: clock) { _ in Issue.record("Unexpected browser request") }
                }
                #expect(await server.requests.count == index + 1)
            }
        }
    }

    /// The usual port written out and capital letters are still the same address.
    @Test(arguments: ["https://app.quebragalho.dev", "https://app.quebragalho.dev:443", "https://APP.quebragalho.dev"])
    func theAddressOfTheServiceIsAccepted(address: String) async throws {
        func at(_ reply: HTTPResponse) -> HTTPResponse {
            var copy = reply
            copy.body = Data(String(decoding: reply.body, as: UTF8.self).replacingOccurrences(of: host, with: address).utf8)
            return copy
        }
        let server = DeviceServer([at(discovery), at(code), success])
        var links: [String] = []
        _ = try await client(server).signIn(clock: clock) { links.append($0.link.absoluteString) }
        #expect(links == [address + "/confirm?user_code=TEST-ABCD"])
        #expect(try await vault.secret(for: ref) == issued)
    }

    /// One address out of place is enough, whichever it is.
    @Test(arguments: ["/start", "/poll", "/confirm", "/revoke"]) func everyAddressHasToBeTheOneOfTheService(path: String) async {
        var bad = discovery
        bad.body = Data(String(decoding: bad.body, as: UTF8.self)
            .replacingOccurrences(of: host + path, with: "https://login.quebragalho.dev" + path).utf8)
        let server = DeviceServer([bad, code])
        await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) {
            try await client(server).signIn(clock: clock) { _ in Issue.record("Unexpected browser request") }
        }
        #expect(await server.requests.count == 1)
    }

    /// Whatever comes after `#` never reaches the server: an address that has it is not one of the service.
    @Test(arguments: ["/start", "/poll", "/confirm", "/revoke"]) func anAddressWithAFragmentIsRefused(path: String) async {
        var bad = discovery
        bad.body = Data(String(decoding: bad.body, as: UTF8.self).replacingOccurrences(of: host + path, with: host + path + "#part").utf8)
        let server = DeviceServer([bad, code])
        await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) {
            try await client(server).signIn(clock: clock) { _ in Issue.record("Unexpected browser request") }
        }
        #expect(await server.requests.count == 1)
    }

    @Test func signOutRemovesOnlyAfterRevocationOrWarnsOffline() async throws {
        for status in [204, 401, 503, 0] {
            let server = DeviceServer([status == 0 ? nil : discovery, response(status)])
            try await vault.setSecret(issued, for: ref)
            let revoked = try await client(server).signOut()
            #expect(revoked == [204, 401].contains(status))
            #expect(try await vault.secret(for: ref) == nil)
            if status != 0 {
                let last = await server.requests.last
                #expect(last?.url.path == "/revoke")
                #expect(last?.method == "POST")
                #expect(last?.headers["Authorization"] == "Bearer " + issued.reveal())
            }
        }
    }

    @Test func failedSaveRevokesImmediately() async {
        let server = DeviceServer([discovery, code, success, response(204)])
        await #expect(throws: QuebraGalhoSignIn.Failure.storage) {
            try await client(server, store: EnvironmentSecretStore(environment: [:])).signIn(clock: clock) { _ in }
        }
        #expect(await server.requests.last?.url.path == "/revoke")
    }

    @Test func revokeAddressCannotBeAnotherSubdomain() async throws {
        var other = discovery
        other.body = Data(String(decoding: other.body, as: UTF8.self)
            .replacingOccurrences(of: host + "/revoke", with: "https://other.quebragalho.dev/revoke").utf8)
        let server = DeviceServer([other, response(204)])
        try await vault.setSecret(issued, for: ref)
        #expect(try await !client(server).signOut())
        #expect(await server.requests.count == 1)
        #expect(try await vault.secret(for: ref) == nil)
    }

    @Test func cancellingWhileWaitingStopsTheNextPoll() async throws {
        let server = DeviceServer([discovery, code, success])
        let operation = Task {
            try await client(server).signIn(clock: clock) { approval in
                #expect(approval.spokenCode == "T E S T - A B C D")
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(await server.requests.count == 2)
        #expect(try await vault.secret(for: ref) == nil)
    }

    @Test func theSameLoginSuppliesBothCatalogsAndSurvivesReopening() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = response(200, """
        {"data":[{"id":"z-first","type":"text"},{"id":"a-second","type":"text"},
        {"id":"decide","type":"decision"},{"id":"hidden","type":"image"}]}
        """)
        let server = DeviceServer([discovery, code, success, list, response(401)])
        var links: [URL] = []
        let account = QuebraGalhoAccount(client: client(server), defaults: defaults, open: { links.append($0); return true })
        account.signIn(clock: clock)
        await account.settle()
        #expect(account.phase == .connected("Versailles · Mac 2"))
        #expect(links.count == 1)
        #expect(account.state.models(for: .quebraGalho()) == ["z-first", "a-second"])
        #expect(account.state.models(for: .quebraGalhoDecision()) == ["decide"])
        #expect(account.state.selection(for: .quebraGalho(model: "a-second")) == "a-second")
        #expect(account.state.selection(for: .quebraGalho(model: "missing")) == "z-first")
        let saved = ProvidersConfiguration(providers: [
            .quebraGalho(model: "not-allowed"), .quebraGalhoDecision(model: "old"), .openCode(),
        ])
        let replacements = account.state.replacements(in: saved)
        #expect(replacements.map(\.model) == ["z-first", "decide"])
        #expect(replacements.last?.capabilities.contains(.decisionBox) == false)
        #expect(account.state.replacements(in: .init(providers: replacements)).isEmpty)
        #expect(replacements.allSatisfy(account.state.allows))
        var ownKey = ConfiguredProvider.quebraGalho()
        ownKey.secretRef = SecretRef(name: "provider.quebragalho-2.apiKey")
        #expect(account.state.withLogin(ownKey).secretRef == ref)
        ownKey.baseURL = URL(string: "https://other.example/v1")
        #expect(account.state.withLogin(ownKey) == ownKey)
        #expect(!account.state.allows(.quebraGalho(model: "not-allowed")))
        let request = try #require(await server.requests.last)
        #expect(request.url.absoluteString == "https://api.quebragalho.dev/v1/models")
        #expect(request.headers["Authorization"] == "Bearer " + issued.reveal())
        let reopened = QuebraGalhoAccount(client: client(server), defaults: defaults, open: { _ in Issue.record("Unexpected login"); return true })
        await reopened.load()
        #expect(reopened.phase == .reconnect)
        #expect(reopened.state.models(for: .quebraGalho()).isEmpty)
    }

    @Test func approvalLinkCannotCarryPrivateFields() async {
        for replacement in ["user_code=TEST-ABCD&device_code=private-fixture", "user_code=OTHER", "access_token=qg-sk-fake"] {
            var challenge = code
            challenge.body = Data(String(decoding: code.body, as: UTF8.self)
                .replacingOccurrences(of: "user_code=TEST-ABCD", with: replacement).utf8)
            let server = DeviceServer([discovery, challenge])
            await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) {
                try await client(server).signIn(clock: clock) { _ in Issue.record("Unsafe link") }
            }
            #expect(await server.requests.count == 2)
        }
    }

    @Test func aNewLoginDiscoversAgainAndWorksAfterAnOfflineStart() async throws {
        let server = DeviceServer([nil, discovery, code, success])
        let flow = client(server)
        await #expect(throws: QuebraGalhoSignIn.Failure.offline) {
            try await flow.signIn(clock: clock) { _ in Issue.record("Unexpected approval") }
        }
        _ = try await flow.signIn(clock: clock) { _ in }
        let requests = await server.requests
        #expect(requests.prefix(2).allSatisfy { $0.method == "GET" && $0.url.path.hasSuffix("/capabilities") })
    }

    @Test func shorterLifetimeAndMissingSlowDownInterval() async {
        var short = code
        short.body = Data(String(decoding: code.body, as: UTF8.self).replacingOccurrences(of: "900", with: "12").utf8)
        let server = DeviceServer([discovery, short, response(400, #"{"error":"slow_down"}"#), nil])
        await #expect(throws: QuebraGalhoSignIn.Failure.expired) {
            try await client(server).signIn(clock: clock) { _ in }
        }
        #expect(clock.sleeps == [.seconds(3), .seconds(8), .seconds(1)])
    }

    // MARK: - What the page shows when something fails

    private func account(_ server: DeviceServer, store: (any SecretStore)? = nil, defaults: UserDefaults? = nil,
                         open: @escaping @MainActor (URL) -> Bool = { _ in true }) throws -> QuebraGalhoAccount {
        let blank = try #require(UserDefaults(suiteName: "QuebraGalhoSignInTests." + UUID().uuidString))
        return QuebraGalhoAccount(client: client(server, store: store), defaults: defaults ?? blank, open: open)
    }

    /// As a login of another day left it.
    private func remember(_ key: Secret, in defaults: UserDefaults) {
        defaults.set("Versailles · Mac", forKey: "quebraGalho.signIn.name")
        defaults.set(QuebraGalhoAccount.mark(of: key), forKey: "quebraGalho.signIn.mark")
    }

    @Test func aBrowserThatDoesNotOpenLeavesTheCodeAndSaysSo() async throws {
        let server = DeviceServer([discovery, code])
        var attempts = 0
        let account = try account(server, open: { _ in attempts += 1; return attempts > 1 })
        account.signIn(clock: ContinuousClock())
        while account.phase == .starting { await Task.yield() }
        guard case let .waiting(approval) = account.phase else { Issue.record("Expected the code"); return }
        #expect(approval.code == "TEST-ABCD")
        #expect(account.notice?.isEmpty == false)
        account.reopen()
        #expect(account.notice == nil)
        account.cancel()
        #expect(account.phase == .signedOut)
        await account.settle()
        #expect(account.phase == .signedOut && account.notice == nil)
        #expect(await server.requests.count == 2)
    }

    /// A page that cannot observe the account is told of every step, and its copy answers the same.
    @Test func whoKeepsACopyHearsEveryStep() async throws {
        let list = response(200, #"{"data":[{"id":"writer","type":"text"}]}"#)
        let server = DeviceServer([discovery, code, success, list])
        final class Steps { var all: [QuebraGalhoAccount.State] = []; weak var account: QuebraGalhoAccount? }
        let steps = Steps()
        let defaults = try #require(UserDefaults(suiteName: "QuebraGalhoSignInTests." + UUID().uuidString))
        let account = QuebraGalhoAccount(client: client(server), defaults: defaults, open: { _ in false }, languages: ["en-US"],
                                         stateChanged: { if let now = steps.account?.state { steps.all.append(now) } })
        steps.account = account
        account.signIn(clock: clock)
        await account.settle()
        let phases = steps.all.map(\.phase).reduce(into: [QuebraGalhoAccount.Phase]()) { if $0.last != $1 { $0.append($1) } }
        #expect(phases.count == 3 && phases.first == .starting && phases.last == .connected("Versailles · Mac 2"))
        #expect(steps.all.contains { $0.notice == "The browser didn’t open. Copy the link and open it in your browser." })
        let copy = try #require(steps.all.last)
        #expect(copy == account.state && copy.connected && !copy.isIdle)
        #expect(copy.models(for: .quebraGalho()) == ["writer"] && !copy.allows(.quebraGalho(model: "other")))
        #expect(copy.replacements(in: .init(providers: [.quebraGalho(model: "other")])).map(\.model) == ["writer"])
    }

    @Test(arguments: [("pt-BR", "O código venceu."), ("en-US", "The code expired.")]) func aFailureIsSaidInTheLanguageAskedFor(_ language: String, _ words: String) {
        #expect(QuebraGalhoSignIn.Failure.expired.message(preferredLanguages: [language]) == words)
    }

    @Test func aNewTryRightAfterCancellingWorks() async throws {
        let server = DeviceServer([discovery, code, discovery, code, success, response(200, #"{"data":[{"id":"writer","type":"text"}]}"#)])
        let account = try account(server)
        account.signIn(clock: ContinuousClock())
        while account.phase == .starting { await Task.yield() }
        account.cancel()
        account.signIn(clock: clock)
        #expect(account.phase == .starting)
        await account.settle()
        #expect(account.connected)
        #expect(account.state.models(for: .quebraGalho()) == ["writer"])
        #expect(try await vault.secret(for: ref) == issued)
    }

    /// The approval arrives at the same time as the cancel: the key is nobody's, so it is revoked.
    @Test(arguments: [true, false]) func aKeyThatArrivesAfterCancellingIsRevoked(online: Bool) async throws {
        let holder = LockedAccount()
        let server = DeviceServer([discovery, code, success, online ? response(204) : nil]) { request in
            if request.url.path == "/poll" { await holder.cancel() }
        }
        let account = try account(server)
        holder.account = account
        account.signIn(clock: clock)
        await account.settle()
        #expect(await server.requests.last?.url.path == "/revoke")
        #expect(try await vault.secret(for: ref) == nil)
        // Offline the key is still valid out there, and only the person can end it.
        #expect(account.phase == (online ? .signedOut : .failed(.revokeManually)))
    }

    @MainActor private final class LockedAccount {
        weak var account: QuebraGalhoAccount?
        func cancel() { account?.cancel() }
    }

    @Test(arguments: [true, false]) func aVaultThatRefusesTheKeyNeverEndsConnected(online: Bool) async throws {
        let server = DeviceServer([discovery, code, success, online ? response(204) : nil])
        let account = try account(server, store: StubbornVault(writes: false))
        account.signIn(clock: clock)
        await account.settle()
        #expect(account.phase == .failed(online ? .storage : .revokeManually))
        // Opening the page again forgets the failure, except for a key still to be revoked.
        await account.load()
        #expect(account.phase == (online ? .signedOut : .failed(.revokeManually)))
    }

    @Test func aVaultThatCannotBeReadIsNoLostLogin() async throws {
        let defaults = try #require(UserDefaults(suiteName: "QuebraGalhoSignInTests." + UUID().uuidString))
        remember(issued, in: defaults)
        let locked = try account(DeviceServer([]), store: StubbornVault(issued, reads: false), defaults: defaults)
        await locked.load()
        #expect(locked.connected)
        #expect(locked.notice?.isEmpty == false)
        #expect(locked.state.allows(.quebraGalho(model: "anything")))
        let empty = try account(DeviceServer([]), store: StubbornVault(), defaults: defaults)
        await empty.load()
        #expect(empty.phase == .reconnect)
    }

    @Test func aKeyThatCannotBeErasedKeepsTheAccount() async throws {
        let defaults = try #require(UserDefaults(suiteName: "QuebraGalhoSignInTests." + UUID().uuidString))
        remember(issued, in: defaults)
        let list = response(200, #"{"data":[{"id":"writer","type":"text"}]}"#)
        let account = try account(DeviceServer([list, discovery, response(204)]), store: StubbornVault(issued, writes: false), defaults: defaults)
        await account.load()
        account.signOut()
        await account.settle()
        #expect(account.phase == .connected("Versailles · Mac"))
        #expect(account.notice?.isEmpty == false)
    }

    @Test func aServerThatStumblesDoesNotEndTheLogin() async throws {
        let server = DeviceServer([discovery, code, response(502, "<html>"), response(503), success])
        _ = try await client(server).signIn(clock: clock) { _ in }
        #expect(try await vault.secret(for: ref) == issued)
        #expect(clock.sleeps == [3, 3, 3].map { Duration.seconds($0) })
    }

    @Test func reconnectingAndCancellingStillAsksToReconnect() async throws {
        let account = try account(DeviceServer([discovery, code]))
        account.requireReconnect()
        account.signIn(clock: ContinuousClock())
        while account.phase == .starting { await Task.yield() }
        account.cancel()
        #expect(account.phase == .reconnect)
        await account.settle()
    }

    // MARK: - No key left behind, none thrown away

    /// The person gives up while the keychain is still writing: signed out, the key revoked, and the pasted one back.
    @Test(arguments: [nil, Secret("pasted-before")]) func cancellingWhileTheVaultWritesEndsSignedOut(before: Secret?) async throws {
        actor SlowVault: SecretStore {
            var kept: Secret?
            let writing: @Sendable () async -> Void
            init(_ kept: Secret?, writing: @escaping @Sendable () async -> Void) { (self.kept, self.writing) = (kept, writing) }
            func secret(for ref: SecretRef) -> Secret? { kept }
            func setSecret(_ secret: Secret, for ref: SecretRef) async { await writing(); kept = secret }
            func removeSecret(for ref: SecretRef) { kept = nil }
        }
        let holder = LockedAccount()
        let slow = SlowVault(before) { await holder.cancel() }
        let server = DeviceServer([discovery, code, success, response(204)])
        let account = try account(server, store: slow)
        holder.account = account
        account.signIn(clock: clock)
        await account.settle()
        #expect(account.phase == .signedOut)
        #expect(await slow.kept == before)
        let last = try #require(await server.requests.last)
        #expect(last.url.path == "/revoke" && last.headers["Authorization"] == "Bearer " + issued.reveal())
        await account.load()
        #expect(account.phase == .signedOut)
    }

    /// A success the app cannot use: whatever key came in it is revoked, and nothing is saved.
    @Test(arguments: [
        #"{"access_token":"KEY","api_key":{"name":5}}"#, #"{"access_token":"KEY","interval":"5"}"#, #"{"access_token":"KEY","error":7}"#,
        #"{"access_token":"KEY","error":"strange"}"#, #"{"access_token":"KEY","padding":"PADDING"}"#,
    ], [true, false]) func aSuccessThatCannotBeReadRevokesItsKey(body: String, online: Bool) async throws {
        let text = body.replacingOccurrences(of: "KEY", with: issued.reveal())
            .replacingOccurrences(of: "PADDING", with: String(repeating: "x", count: 70_000))
        let server = DeviceServer([discovery, code, response(200, text), online ? response(204) : nil])
        await #expect(throws: online ? QuebraGalhoSignIn.Failure.unavailable : .revokeManually) {
            try await client(server).signIn(clock: clock) { _ in }
        }
        #expect(await server.requests.last?.headers["Authorization"] == "Bearer " + issued.reveal())
        #expect(try await vault.secret(for: ref) == nil)
    }

    @Test(arguments: ["sk-other-service", "qg-sk-", "qg-sk-with space", "qg-sk-line\\nbreak", ""])
    func onlyAKeyOfTheServiceIsSaved(value: String) async throws {
        let server = DeviceServer([discovery, code, response(200, #"{"access_token":"\#(value)"}"#), response(204)])
        await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) { try await client(server).signIn(clock: clock) { _ in } }
        #expect(try await vault.secret(for: ref) == nil)
        // What cannot go in a header is not sent anywhere.
        #expect(await server.requests.allSatisfy { $0.headers["Authorization"].map { !$0.dropFirst(7).contains { $0.isWhitespace } } ?? true })
    }

    @Test func anAnswerFarTooLargeEndsTheLogin() async throws {
        for index in [0, 1] {
            var replies = [discovery, code]
            replies[index].body.append(Data(repeating: 0x20, count: 70_000))
            let server = DeviceServer(replies)
            await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) {
                try await client(server).signIn(clock: clock) { _ in Issue.record("Unexpected approval") }
            }
        }
    }

    /// Not a dropped connection: it would answer the same for ten minutes.
    @Test func aRedirectToAnotherServerEndsTheLogin() async throws {
        let server = DeviceServer([discovery, code, response(0), success])
        await #expect(throws: QuebraGalhoSignIn.Failure.unavailable) { try await client(server).signIn(clock: clock) { _ in } }
        #expect(await server.requests.count == 3)
        #expect(clock.sleeps == [.seconds(3)])
    }

    // MARK: - The name and the key go together

    /// Only the name the service is known to give, with a number at the most: nothing else that comes in the answer is kept.
    @Test(arguments: [
        ("Versailles · Mac", "Versailles · Mac"), ("Versailles · Mac 12", "Versailles · Mac 12"), ("private-fixture", nil), ("TEST-ABCD", nil),
        ("Versailles · Mac TEST-ABCD", nil), ("Versailles · Mac private-fixture", nil), ("Versailles · Mac KEY", nil), ("KEY", nil), ("", nil),
        ("Versailles · Mac 1234", nil), ("Versailles · Mac ", nil),
    ] as [(String, String?)]) func onlyTheNameOfTheDeviceIsKept(sent: String, kept: String?) async throws {
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let name = sent.replacingOccurrences(of: "KEY", with: issued.reveal())
        let server = DeviceServer([discovery, code, response(200, #"{"access_token":"\#(issued.reveal())","api_key":{"name":"\#(name)"}}"#), response(500)])
        let account = try account(server, defaults: defaults)
        account.signIn(clock: clock)
        await account.settle()
        #expect(account.phase == .connected(kept ?? "Versailles · Mac"))
        let saved = String(describing: defaults.persistentDomain(forName: suite) ?? [:])
        #expect(saved.contains("Versailles") && !["private-fixture", "TEST-ABCD", issued.reveal()].contains { saved.contains($0) })
    }

    /// A list that repeats the key as a model does not take it to the page nor to the file.
    @Test func aKeyIsNeverOfferedAsAModel() async throws {
        let list = response(200, """
        {"data":[{"id":"qg-sk-a","type":"text"},{"id":"\(issued.reveal())","type":"text"},{"id":"writer","type":"text","display_name":"qg-sk-b"}]}
        """)
        let account = try account(DeviceServer([discovery, code, success, list]))
        account.signIn(clock: clock)
        await account.settle()
        #expect(account.catalog?.map(\.id) == ["writer"])
        #expect(account.catalog?.first?.displayName == nil)
    }

    /// Another key in the place of the one of the login: the name goes, the key stays, and the service is not told anything.
    @Test(arguments: [true, false]) func theNameIsOnlyShownWithItsOwnKey(reopened: Bool) async throws {
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = response(200, #"{"data":[{"id":"writer","type":"text"}]}"#)
        let server = DeviceServer([discovery, code, success, list, discovery, response(204)])
        let first = try account(server, defaults: defaults)
        first.signIn(clock: clock)
        await first.settle()
        #expect(first.connected)
        let other = Secret("qg-sk-other_" + UUID().uuidString)
        try await vault.setSecret(other, for: ref)
        let account = reopened ? try account(server, defaults: defaults) : first
        if reopened { await account.load() } else { account.signOut(); await account.settle() }
        #expect(account.phase == .signedOut)
        #expect(try await vault.secret(for: ref) == other)
        #expect(await server.requests.count == 4)
    }

    /// The vault says it saved, and did not: the name of the new account would come with the key of the old one.
    @Test func aKeyThatWasNotReallySavedEndsTheLogin() async throws {
        struct Silent: SecretStore {
            func secret(for ref: SecretRef) async throws -> Secret? { Secret("pasted-before") }
            func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
            func removeSecret(for ref: SecretRef) async throws {}
        }
        let server = DeviceServer([discovery, code, success, response(204)])
        let account = try account(server, store: Silent())
        account.signIn(clock: clock)
        await account.settle()
        #expect(account.phase == .failed(.storage))
        #expect(await server.requests.last?.headers["Authorization"] == "Bearer " + issued.reveal())
    }

    /// What a command was already using does not go on with a key that was signed out, and no copy of it is left.
    @Test(arguments: [true, false]) func signingOutEndsTheKeyEverywhereHere(online: Bool) async throws {
        let old = ProvidersConfiguration.oldQuebraGalhoKey
        try await vault.setSecret(issued, for: ref)
        try await vault.setSecret(issued, for: old)
        let server = DeviceServer(online ? [discovery, response(204)] : [nil])
        let base = try #require(URL(string: "https://api.quebragalho.dev/v1"))
        let writer = OpenAICompatibleGenerator(configuration: .init(baseURL: base, model: "writer", apiKey: issued), transport: server)
        #expect(try await client(server).signOut() == online)
        #expect(try await vault.secret(for: ref) == nil)
        #expect(try await vault.secret(for: old) == nil)
        let sent = await server.requests.count
        do {
            for try await _ in writer.generate(.init(messages: [ChatMessage(role: .user, content: [.text("a")])])) {}
            Issue.record("Expected a refusal")
        } catch { #expect(QuebraGalhoAPI.rejected(error)) }
        #expect(await server.requests.count == sent)
    }

    @Test func theDeviceNameGoesCleanAndShort() async throws {
        let server = DeviceServer([discovery, code, success])
        let name = "Mac\u{0}Book\n\u{2028}\u{200B} Pro" + String(repeating: "x", count: 80)
        _ = try await client(server, device: name).signIn(clock: clock) { _ in }
        let sent = try JSONDecoder().decode([String: String].self, from: #require(await server.requests[1].body))
        #expect(sent["device_label"] == "MacBook Pro" + String(repeating: "x", count: 53))
    }

    /// Another key saved while the old one is being revoked is not erased with it.
    @Test func signingOutErasesOnlyTheKeyItRevoked() async throws {
        let (vault, ref) = (vault, ref)
        try await vault.setSecret(issued, for: ref)
        let server = DeviceServer([discovery, response(204)]) { request in
            if request.url.path == "/revoke" { try? await vault.setSecret(Secret("pasted-meanwhile"), for: ref) }
        }
        #expect(try await client(server).signOut())
        #expect(await server.requests.last?.headers["Authorization"] == "Bearer " + issued.reveal())
        #expect(try await vault.secret(for: ref) == Secret("pasted-meanwhile"))
    }

    /// A command that got a 401 says the key is over: it is not sent again, and the page offers the login.
    @Test func aKeyRefusedDuringUseIsNotSentAgain() async throws {
        let base = try #require(URL(string: "https://api.quebragalho.dev/v1"))
        let list = response(200, #"{"data":[{"id":"writer","type":"text"}]}"#)
        let server = DeviceServer([response(401), list])
        let decision = JevDecisionProvider(configuration: .init(baseURL: base, apiKey: issued), transport: server)
        let writer = OpenAICompatibleGenerator(configuration: .init(baseURL: base, model: "writer", apiKey: issued), transport: server)
        let question = DecisionRequest(evidence: [NamedEvidence(key: "state", value: .text("a"))],
                                       questions: ["a": DecisionQuestion(instructions: "?", kind: .noul)])
        for _ in 0..<2 {
            do { _ = try await decision.decide(question); Issue.record("Expected a refusal") }
            catch { #expect(QuebraGalhoAPI.rejected(error)) }
        }
        do {
            for try await _ in writer.generate(.init(messages: [ChatMessage(role: .user, content: [.text("a")])])) {}
            Issue.record("Expected a refusal")
        } catch { #expect(QuebraGalhoAPI.rejected(error)) }
        #expect(await server.requests.count == 1)

        let defaults = try #require(UserDefaults(suiteName: "QuebraGalhoSignInTests." + UUID().uuidString))
        remember(issued, in: defaults)
        try await vault.setSecret(issued, for: ref)
        let account = try account(server, defaults: defaults)
        await account.load()
        #expect(account.phase == .reconnect)
        #expect(await server.requests.count == 1)

        // A refusal that was a stumble of the service: the test in Settings asks again, and commands work once more.
        _ = await ProviderConnectionTester(secretStore: vault, transport: server, configuration: nil).test(.quebraGalho())
        #expect(await server.requests.count == 2)
        #expect(!QuebraGalhoAPI.isRefused(issued))
    }

    @Test func signingInAndOutDropTheSavedOrigin() async throws {
        let originRef = SecretRef(name: "origin/\(ref.name)")
        let origin = try #require(SecretOrigin(url: URL(string: "https://api.quebragalho.dev/v1")!))
        try await SecretOriginBinding.bind(origin, to: ref, in: vault)
        let server = DeviceServer([discovery, code, success])
        _ = try await client(server).signIn(clock: clock) { _ in }
        #expect(try await vault.secret(for: originRef) == nil)
        try await SecretOriginBinding.bind(origin, to: ref, in: vault)
        let out = DeviceServer([discovery, response(204)])
        _ = try await client(out).signOut()
        #expect(try await vault.secret(for: originRef) == nil)
    }
}
