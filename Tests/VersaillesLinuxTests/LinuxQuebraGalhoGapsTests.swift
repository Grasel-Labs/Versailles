import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private let service = "https://app.quebragalho.dev"
private let page = service + "/confirm?user_code=TEST-ABCD"
private let issued = "qg-sk-fake_for_testing"
private let both = #"{"id":"writer","type":"text"},{"id":"decider","type":"decision"}"#

private extension [SettingsLine] {
    func button(_ id: String) -> (title: String, look: SettingsLine.Look, enabled: Bool)? {
        for case let .button(found, title, look, enabled) in self where found == id { return (title, look, enabled) }
        return nil
    }
    var failures: [String] { compactMap { if case let .status(.bad, words) = $0 { words } else { nil } } }
}

/// A keyring with no Secret Service behind it: every access is refused as locked.
private struct NoKeyring: SecretStore {
    private let problem = LinuxSecretStore.problem("read", refusal: 1, code: 2)
    private let writeProblem = LinuxSecretStore.problem("write", refusal: 1, code: 2)
    func secret(for ref: SecretRef) async throws -> Secret? { throw problem }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw writeProblem }
    func removeSecret(for ref: SecretRef) async throws { throw problem }
}

/// A vault that still holds an old key and refuses to save a new one.
private final class OldKeyVault: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String: Secret]
    init(keeping key: Secret, at ref: SecretRef) { kept = [ref.name: key] }

    func secret(for ref: SecretRef) async throws -> Secret? { lock.withLock { kept[ref.name] } }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        throw LinuxSecretStore.problem("write", refusal: 1, code: 2)
    }
    func removeSecret(for ref: SecretRef) async throws { _ = lock.withLock { kept.removeValue(forKey: ref.name) } }
}

/// A clock that only moves when told to: the sign-in wait stops at each poll interval until the test advances it.
private final class StepClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
    }

    private struct Waiter {
        let deadline: Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var waiters: [Int: Waiter] = [:]
    private var nextID = 0

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .nanoseconds(1) }
    var pendingWaiters: Int { lock.withLock { waiters.count } }

    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        try Task.checkCancellation()
        let id: Int? = lock.withLock {
            if deadline <= current { return nil }
            nextID += 1
            return nextID
        }
        guard let id else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    waiters[id] = Waiter(deadline: deadline, continuation: continuation)
                }
            }
        } onCancel: {
            lock.withLock {
                waiters.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func advance(by duration: Duration) {
        let ready: [Waiter] = lock.withLock {
            current = current.advanced(by: duration)
            let keys = waiters.filter { $0.value.deadline <= current }.map(\.key)
            return keys.compactMap { waiters.removeValue(forKey: $0) }
        }
        for waiter in ready { waiter.continuation.resume() }
    }
}

private extension Bench {
    func serve(token: (Int, String)? = nil, revoke: Int = 204, pollError: VersaillesError? = nil) throws {
        let approved = #"{"access_token":"\#(issued)","api_key":{"name":"Versailles · Computador com Linux"}}"#
        for (address, status, body) in [
            (service + "/api/cli/v1/capabilities", 200, """
            {"data":{"device_flow":{"code_url":"\(service)/start","token_url":"\(service)/poll","verification_uri":"\(service)/confirm"},
            "revoke_url":"\(service)/revoke"}}
            """),
            (service + "/start", 200, """
            {"device_code":"private-fixture","user_code":"TEST-ABCD","verification_uri":"\(service)/confirm",
            "verification_uri_complete":"\(page)","interval":5,"expires_in":600}
            """),
            ("https://api.quebragalho.dev/v1/models", 200, #"{"data":[\#(both)]}"#),
        ] {
            transport.addResponse(HTTPResponse(statusCode: status, body: Data(body.utf8)), for: try #require(URL(string: address)))
        }
        if let pollError {
            transport.addRoute(MockHTTPRoute(url: try #require(URL(string: service + "/poll")), error: pollError))
        } else {
            transport.addResponse(HTTPResponse(statusCode: token?.0 ?? 200, body: Data((token?.1 ?? approved).utf8)),
                                  for: try #require(URL(string: service + "/poll")))
        }
        transport.addResponse(HTTPResponse(statusCode: revoke, body: Data()), for: try #require(URL(string: service + "/revoke")))
    }

    func settled() async {
        await settings.quebraGalhoModel?.settle()
        let turns = await settings.turns
        await withCheckedContinuation { done in _ = turns.yield { _ in done.resume() } }
    }

    func waitForTheCode() async {
        await take("provider.quebragalho.signIn\t")
        await pollWhile { if case .waiting = await settings.quebraGalho.phase { false } else { true } }
    }

    func signIn() async {
        await take("provider.quebragalho.signIn\t")
        await settled()
    }

    func paths() -> [String] { transport.recordedRequests().map(\.url.path) }
}

private func opened(_ language: String = "pt-BR", saved: [ConfiguredProvider] = [.jev()],
                    secrets: any SecretStore = InMemorySecretStore(), waits: Bool = false,
                    browser: Bool = true, pollError: VersaillesError? = nil,
                    _ change: @Sendable (inout WindowsSettings.Outside) -> Void = { _ in }) async throws -> Bench {
    let visited = Asked()
    let bench = try Bench(languages: [language], saved: saved, secrets: secrets) {
        if !waits { $0.signInClock = RecordingClock() }
        $0.version = "9.8.7"
        $0.device = Here.says($0.device)
        $0.openSignIn = { visited.note($0.absoluteString); return browser }
        change(&$0)
    }
    try bench.serve(pollError: pollError)
    await bench.settings.show(welcome: false)
    return bench
}

/// What the shared login tests do not cover on Linux: no keyring at all, the network
/// dropping in the middle of the wait, and the app log staying clean.
@MainActor
@Suite("Linux QuebraGalho login: what was missing", .timeLimit(.minutes(5)))
struct LinuxQuebraGalhoGapsTests {

    @Test(arguments: ["pt-BR", "en-US"]) func withoutAKeyringTheKeyIsNeverKeptAndTheOldOneStays(_ language: String) async throws {
        func say(_ pt: String, _ english: String) -> String { language == "pt-BR" ? pt : english }
        // A pasted key from before stays where it was when the closed vault refuses the new one.
        let old = Secret("qg-sk-old_antiga-1234")
        let vault = OldKeyVault(keeping: old, at: QuebraGalhoSignIn.reference)
        let bench = try await opened(language, secrets: vault)
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.signIn()
        let lines = await bench.settings.providersPage
        #expect(lines.failures.contains(say("Não foi possível salvar a chave. Ela foi revogada.",
                                            "Couldn’t save the key. It was revoked.")))
        #expect(lines.button("provider.quebragalho.signIn")?.title == say("Tentar de novo", "Try Again"))
        // The new key was revoked at the service, and the old one is still the one on this computer.
        #expect(bench.paths().contains("/revoke"))
        #expect(try await vault.secret(for: QuebraGalhoSignIn.reference) == old)
        #expect(try await bench.key("provider.quebragalho.apiKey") == old.reveal())
        #expect(await bench.settings.quebraGalho.phase == .failed(.storage))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func theNetworkDroppingInTheMiddleAnswersOfflineAndKeepsNothing(_ language: String) async throws {
        func say(_ pt: String, _ english: String) -> String { language == "pt-BR" ? pt : english }
        let clock = StepClock()
        let bench = try await opened(language, waits: true, pollError: .network("offline")) { $0.signInClock = clock }
        defer { bench.end() }
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.waitForTheCode()
        #expect(bench.paths().filter { $0 == "/poll" }.isEmpty, "the poll waits for its interval")
        // The interval ends and /poll fails with the network down: the wait goes on in silence and keeps no key.
        clock.advance(by: .seconds(5))
        await pollWhile { bench.paths().filter { $0 == "/poll" }.isEmpty || clock.pendingWaiters == 0 }
        #expect(bench.paths().filter { $0 == "/poll" }.count == 1)
        let waiting = await bench.settings.quebraGalho.phase
        if case .waiting = waiting {} else { Issue.record("a dropped poll ended the wait: \(waiting)") }
        let waitingLines = await bench.settings.providersPage
        #expect(waitingLines.failures.isEmpty, "a dropped poll is retried in silence")
        #expect(try await bench.key("provider.quebragalho.apiKey") == nil)
        await bench.take("provider.quebragalho.cancel\t")
        await bench.settled()
        let lines = await bench.settings.providersPage
        #expect(lines.failures.isEmpty, "giving up is no failure")
        #expect(try await bench.key("provider.quebragalho.apiKey") == nil)
        #expect(lines.button("provider.quebragalho.signIn")?.title == say("Entrar com o QuebraGalho", "Sign In with QuebraGalho"))
    }

    @Test func theAppLogHasNoCodeKeyOrAccountName() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-log-test-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("success", isDirectory: true)
        let failedFolder = root.appendingPathComponent("failed", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = FailureLogStore(directoryURL: folder, appVersion: "0.3.0")
        try await log.setEnabled(true)
        let bench = try await opened("pt-BR", saved: [.quebraGalho()]) { $0.failureLog = log }
        defer { bench.end() }
        bench.defaults.set(true, forKey: FailureLogStore.defaultsKey)
        let trace = WindowsTrace.open(in: folder, suite: bench.suite)
        // Turn the opt-in on before the login so a leak in its own path reaches the log.
        await bench.settings.show(welcome: false)
        await bench.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await bench.signIn()
        #expect(try await bench.key("provider.quebragalho.apiKey") == issued)
        // A settings failure while the log is on writes through the real failure log.
        await bench.take("privacy.log\t1")
        try Data("{not valid json".utf8).write(to: bench.store.fileURL)
        await bench.settings.show(welcome: false)
        let entries = try await log.recentEntries(limit: 50)
        #expect(entries.contains { $0.code == "settings.load" || $0.code == "settings.save" },
                "the failure log path was not exercised: \(entries.map(\.code))")

        // The failing sign-in path too, with a log of its own on.
        let failedLog = FailureLogStore(directoryURL: failedFolder, appVersion: "0.3.0")
        let failed = try await opened("en-US", pollError: .network("offline")) { $0.failureLog = failedLog }
        defer { failed.end() }
        failed.defaults.set(true, forKey: FailureLogStore.defaultsKey)
        await failed.settings.show(welcome: false)
        let failedTrace = WindowsTrace.open(in: failedFolder, suite: failed.suite)
        await failed.take("privacy.log\t1")
        await failed.take("provider.add\t", "provider.addKind:quebraGalho\t")
        await failed.signIn()
        let failedPhase = await failed.settings.quebraGalho.phase
        if case .failed = failedPhase {} else { Issue.record("the offline login did not fail: \(failedPhase)") }
        #expect(try await failed.key("provider.quebragalho.apiKey") == nil)
        let failedEntries = try await failedLog.recentEntries(limit: 50)

        trace.flush()
        failedTrace.flush()
        let files = [folder, failedFolder].flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        let written = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let allEntries = entries + failedEntries
        let joined = written + allEntries.map(\.message).joined(separator: "\n") + allEntries.map(\.code).joined(separator: "\n")
        for forbidden in ["TEST-ABCD", issued, "private-fixture", "Computador com Linux", page] {
            #expect(!joined.contains(forbidden), "leaked into the log: \(forbidden)")
        }
    }
}
