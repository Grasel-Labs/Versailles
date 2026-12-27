import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestServer

/// The real transport, with a server on this computer that never answers.
@Suite struct SpeechGivenUpTests {
    @Test(.timeLimit(.minutes(1))) func anUploadGivenUpOnIsCancelledAndNotANetworkFailure() async throws {
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        let server = try LocalHTTPServer(signal: { arrived.yield() })
        defer { server.stop() }
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let provider = OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(baseURL: server.url("/silent")),
                                                  transport: URLSessionTransport(keepAlive: nil))
        let session = try await provider.makeSession(locale: "pt-BR", format: format)
        try await session.append(AudioChunk(format: format, data: Data(repeating: 1, count: 640), hostTimeNanos: 1))
        let reading = Task { try await session.finishInput() }
        for await _ in arrivals { break }
        reading.cancel()
        await #expect(throws: VersaillesError.cancelled) { try await reading.value }
    }

    /// Being there is saying anything, even that there is no such page.
    @Test func anyAnswerAtAllCountsAsBeingThere() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        let transport = URLSessionTransport(keepAlive: nil)
        #expect(await transport.answers(server.url("/no-such-page")))
        #expect(await !transport.answers(try #require(URL(string: "http://127.0.0.1:1"))))
    }
}
