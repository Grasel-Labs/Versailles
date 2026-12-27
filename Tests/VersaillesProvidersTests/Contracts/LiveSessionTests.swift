import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesTestServer

/// Sessions are numbers, and each answers only when the test says so.
private final class Lines: Sendable {
    private let lines = (0..<4).map { _ in AsyncStream<Bool>.makeStream() }
    private let silence = AsyncStream<Void>.makeStream()
    private let opened = AsyncStream<Int>.makeStream()
    private let asked = AsyncStream<Int>.makeStream()
    private let count = NSLock()
    nonisolated(unsafe) private var made = 0

    func open() -> Int {
        let id = count.withLock { defer { made += 1 }; return made }
        opened.continuation.yield(id)
        return id
    }
    var sessionsMade: Int { count.withLock { made } }

    func answer(_ session: Int, _ says: Bool = true) { lines[session].continuation.yield(says) }
    /// The check has waited long enough for the session in use.
    func fallSilent() { silence.continuation.yield() }
    func waitUntilOpened(_ id: Int) async { for await made in opened.stream where made == id { return } }
    func waitUntilAsked(_ ids: Set<Int>) async {
        var left = ids
        for await session in asked.stream {
            left.remove(session)
            if left.isEmpty { return }
        }
    }

    var session: LiveSession<Int> {
        LiveSession(open: { self.open() }, answers: { session, _ in
            self.asked.continuation.yield(session)
            for await says in self.lines[session].stream { return says }
            return false
        }, patience: {
            for await _ in self.silence.stream { return }
            throw CancellationError()
        })
    }
}

@Suite("A connection that died in silence", .timeLimit(.minutes(1)))
struct LiveSessionTests {
    private let lines = Lines(), service = ConnectionKeepAlive.Endpoint(host: "service.test", port: 443)

    @Test func staysOnASessionThatAnswers() async {
        let live = lines.session
        lines.answer(0)
        await live.check(service)
        #expect(live.current == 0 && lines.sessionsMade == 1, "nothing more is opened while the connection lives")
    }

    @Test func leavesTheSilentSessionForTheOneThatAnswers() async {
        let live = lines.session
        lines.fallSilent()
        lines.answer(1)
        await live.check(service)
        #expect(live.current == 1 && live.changes == 1 && lines.sessionsMade == 2)
        lines.answer(1)
        await live.check(service)
        #expect(live.current == 1 && lines.sessionsMade == 2, "the new one is kept")
    }

    @Test func aSlowNetworkKeepsItsSession() async {
        let live = lines.session, check = Task { await live.check(service) }
        lines.fallSilent()
        await lines.waitUntilOpened(1)
        #expect(live.current == 0, "the requests go on where they went until the new one answers")
        lines.answer(0)
        await check.value
        #expect(live.current == 0 && live.changes == 0)
    }

    @Test func aFailureAtOnceOpensNothing() async {
        let live = lines.session
        lines.answer(0, false)
        await live.check(service)
        #expect(live.current == 0 && lines.sessionsMade == 1)
    }

    @Test func withNoAnswerAnywhereNothingChanges() async {
        let live = lines.session, check = Task { await live.check(service) }
        lines.fallSilent()
        await lines.waitUntilOpened(1)
        lines.answer(0, false)
        lines.answer(1, false)
        await check.value
        #expect(live.current == 0 && live.changes == 0)
    }

    /// The one in use gives up first: its limit began a second earlier.
    @Test func theNewSessionIsWaitedForAfterTheOldOneFails() async {
        let live = lines.session, check = Task { await live.check(service) }
        lines.fallSilent()
        await lines.waitUntilAsked([1])
        lines.answer(0, false)
        lines.answer(1)
        await check.value
        #expect(live.current == 1)
    }

    /// Two services on one transport are checked at the same time.
    @Test func twoChecksChangeItOnce() async {
        let live = lines.session
        let first = Task { await live.check(service) }, second = Task { await live.check(service) }
        lines.fallSilent()
        lines.fallSilent()
        await lines.waitUntilAsked([1, 2])
        lines.answer(1)
        lines.answer(2)
        _ = await (first.value, second.value)
        #expect(live.changes == 1 && [1, 2].contains(live.current))
    }

    @Test func aCancelledCheckChangesNothing() async {
        let live = lines.session, check = Task { await live.check(service) }
        lines.fallSilent()
        await lines.waitUntilAsked([1])
        check.cancel()
        await check.value
        #expect(live.current == 0 && live.changes == 0)
    }

    /// The transport itself: the opening of the panel and the renewal between uses both leave a silent session, and what was
    /// already running on it ends.
    @Test func theTransportSendsOnTheSessionThatAnswered() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        let first = First()
        let live = LiveSession<URLSessionTransport.Session>(open: {
            #if os(Windows)
            first.of(WindowsHTTPSession())
            #else
            first.of(HTTPConnections(.default))
            #endif
        }, answers: { session, _ in
            // The first one opened is the one in use, and it never answers.
            guard first.is(session) else { return true }
            for await _ in AsyncStream<Void>.makeStream().stream {}
            return false
        }, patience: {})
        let transport = URLSessionTransport(live: live, keepAlive: nil), old = live.current
        let running = transport.stream(HTTPRequest(url: server.url("/stream")))
        await transport.warmUp(host: "service.test", port: 443)
        #expect(live.changes == 1 && live.current !== old)
        #expect(try await transport.send(HTTPRequest(url: server.url("/ok"))).statusCode == 200)
        var bytes = Data()
        for try await piece in running { bytes.append(piece) }
        #expect(String(data: bytes, encoding: .utf8) == "data: one\n\ndata: two\n\n")
    }

    private final class First: @unchecked Sendable {
        private let lock = NSLock()
        private var first: ObjectIdentifier?
        func of<Session: AnyObject>(_ session: Session) -> Session {
            lock.withLock { first = first ?? ObjectIdentifier(session) }
            return session
        }
        func `is`(_ session: AnyObject) -> Bool { lock.withLock { first == ObjectIdentifier(session) } }
    }
}
