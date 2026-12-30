import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// Answers the window query with a prompt of the system that may open and close in the test.
private final class PromptingShell: @unchecked Sendable {
    private let asking = OSAllocatedUnfairLock(initialState: false)
    let shell: FakeShell

    init() {
        let asking = self.asking
        shell = FakeShell { method in
            guard method == "Windows" else { return "null" }
            return #"{"windows":[],"screens":[],"pointer":[0,0],"overview":false,"asking":\#(asking.withLock { $0 })}"#
        }
    }

    func ask() { asking.withLock { $0 = true } }
}

/// Refuses the first request and makes the system prompt appear before the next try.
private final class PromptWhileRefusing: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let screen: PromptingShell
    private var count = 0

    init(_ screen: PromptingShell) { self.screen = screen }

    var requests: Int { lock.withLock { count } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw VersaillesError.unsupported("send") }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        lock.withLock { count += 1 }
        screen.ask()
        return AsyncThrowingStream { $0.finish(throwing: VersaillesError.http(status: 400, bodyPreview: "inventado")) }
    }
}

@Suite("The configured providers stop when the screen goes out of reach")
struct ScreenGuardedProvidersTests {
    private static func seed(_ bench: Bench, _ entry: ConfiguredProvider) async throws {
        try await bench.secrets.setSecret(Secret("chave-inventada"), for: try #require(entry.secretRef))
    }

    private static func text(from generator: any GeneratorProvider) async throws {
        let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("um texto inventado")])])
        for try await _ in generator.generate(request) {}
    }

    @Test func theRetryAfterASystemPromptIsNotSent() async throws {
        let entry = ConfiguredProvider.openAI()
        let bench = try Bench(saved: [entry])
        defer { bench.end() }
        try await Self.seed(bench, entry)
        let prompt = PromptingShell()
        let screen = LinuxScreenSource(reader: LinuxAccessibilityReader(includeConsoleHostsAsOwn: false),
                                       shell: GnomeShell(bus: prompt.shell.way))
        let transport = PromptWhileRefusing(prompt)
        let assembly = WindowsSessionAssembly(secrets: bench.secrets, transport: transport,
                                              configurationStore: bench.store, screen: screen)
        let (registry, _) = await assembly.buildRegistry()
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))

        await #expect(throws: ScreenOutOfReach.systemWindow) { try await Self.text(from: generator) }
        #expect(transport.requests == 1)
    }

    @Test func anUnlockedScreenSendsTheRequest() async throws {
        let entry = ConfiguredProvider.openAI()
        let bench = try Bench(saved: [entry])
        defer { bench.end() }
        try await Self.seed(bench, entry)
        let prompt = PromptingShell()
        let screen = LinuxScreenSource(reader: LinuxAccessibilityReader(includeConsoleHostsAsOwn: false),
                                       shell: GnomeShell(bus: prompt.shell.way))
        let transport = MockHTTPTransport()
        let assembly = WindowsSessionAssembly(secrets: bench.secrets, transport: transport,
                                              configurationStore: bench.store, screen: screen)
        let (registry, _) = await assembly.buildRegistry()
        let generator = try #require(await registry.generatorProvider(requiring: [.textGeneration]))

        _ = try? await Self.text(from: generator)
        #expect(!transport.recordedRequests().isEmpty)
    }
}
