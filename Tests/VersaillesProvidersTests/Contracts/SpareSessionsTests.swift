#if canImport(FoundationNetworking) && !os(Windows)
import Foundation
import FoundationNetworking
import Testing
@testable import VersaillesProviders
import VersaillesTestServer

/// On Linux no session ever goes away, and each holds a descriptor. A program has about a thousand.
@Suite("Sessions kept on Linux", .serialized, .timeLimit(.minutes(2)))
struct SpareSessionsTests {
    /// Other tests open files and sockets meanwhile, so the two numbers are far apart: one for each time, or a handful.
    private let times = 200, handful = 100
    private var descriptors: Int { (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").count) ?? 0 }

    @Test func answersOnSessionsOfTheirOwnDoNotPileUp() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        let transport = URLSessionTransport(keepAlive: nil), before = descriptors
        try #require(before > 0)
        for _ in 0..<times {
            try await HTTPConnectionScope.$requiresFreshConnection.withValue(true) {
                var bytes = Data()
                for try await piece in transport.stream(HTTPRequest(url: server.url("/stream"))) { bytes.append(piece) }
                #expect(String(data: bytes, encoding: .utf8) == "data: one\n\ndata: two\n\n")
            }
        }
        #expect(transport.freshSessionsOpened == times)
        #expect(descriptors - before < handful)
    }

    /// A service that never answers the check, asked again and again while the app is in use.
    @Test func checksNobodyAnswersDoNotPileUp() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        let configuration = URLSessionConfiguration.default, tried = AsyncStream<Void>.makeStream()
        let inUse = HTTPConnections(configuration), first = Once()
        let live = LiveSession<HTTPConnections>(open: { first.isFirst() ? inUse : HTTPConnections(configuration) }, answers: { session, _ in
            if session === inUse {
                for await _ in tried.stream { break }
            } else {
                _ = try? await session.data(for: URLRequest(url: server.url("/ok")))
                tried.continuation.yield()
            }
            return false
        }, patience: {})
        let before = descriptors
        for _ in 0..<times { await live.check(.init(host: "service.test", port: 443)) }
        #expect(live.current === inUse && server.recordedRequests.count == times)
        #expect(descriptors - before < handful)
    }

    /// The connections of the last one may be the ones that just died.
    @Test func theOneLetGoTheLongestAgoIsUsedAgainAndOnlyPastTheLimit() {
        let configuration = URLSessionConfiguration.default
        var seen: [ObjectIdentifier] = []
        for _ in 0..<SpareSessions.limit + 2 { seen.append(ObjectIdentifier(HTTPConnections(configuration).session)) }
        #expect(Set(seen.prefix(SpareSessions.limit)).count == SpareSessions.limit)
        #expect(Array(seen.suffix(2)) == Array(seen.prefix(2)))
        #expect(!seen.contains(ObjectIdentifier(HTTPConnections(.default).session)), "another configuration, another session")
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        func isFirst() -> Bool { lock.withLock { defer { asked = true }; return !asked } }
    }
}
#endif
