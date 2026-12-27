import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// A portable HTTP request independent of URLSession types.
public struct HTTPRequest: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: Duration?

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: Duration? = nil
    ) {
        self.url = url
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    private enum CodingKeys: String, CodingKey {
        case url
        case method
        case headers
        case body
        case timeout
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Lossy like the redacted headers: userinfo (user:password@) is never
        // written to JSON. Decoding stays compatible with previously written
        // JSON that still carries userinfo; such a decoded request must not be
        // resent expecting the credentials to be intact.
        try container.encode(HTTPSafeDescription.urlWithoutUserinfo(url), forKey: .url)
        try container.encode(method, forKey: .method)
        try container.encode(HTTPSafeDescription.redactedHeaders(headers), forKey: .headers)
        try container.encodeIfPresent(body, forKey: .body)
        try container.encodeIfPresent(timeout, forKey: .timeout)
    }

    public var description: String { debugDescription }

    public var debugDescription: String {
        "HTTPRequest(method: \(method), url: \(HTTPSafeDescription.url(url)), headers: {\(HTTPSafeDescription.headers(headers))}, body: \(body?.count ?? 0) bytes)"
    }

    /// A mirror containing only redacted scalar values; the raw body is never reflected.
    public var customMirror: Mirror {
        let children: [(String, Any)] = [
            ("method", method),
            ("url", HTTPSafeDescription.url(url)),
            ("headers", HTTPSafeDescription.redactedHeaders(headers)),
            ("bodyByteCount", body?.count ?? 0),
        ]
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// A portable HTTP response independent of URLSession types.
public struct HTTPResponse: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public var description: String { debugDescription }

    public var debugDescription: String {
        "HTTPResponse(statusCode: \(statusCode), headers: {\(HTTPSafeDescription.headers(headers))}, body: \(body.count) bytes)"
    }

    /// A mirror containing only redacted scalar values; the raw body is never reflected.
    public var customMirror: Mirror {
        let children: [(String, Any)] = [
            ("statusCode", statusCode),
            ("headers", HTTPSafeDescription.redactedHeaders(headers)),
            ("bodyByteCount", body.count),
        ]
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// Formats HTTP values without exposing credentials, secrets, or body bytes.
private enum HTTPSafeDescription {
    private static let sensitiveFragments = ["authorization", "key", "token", "secret", "password", "cookie"]

    static func url(_ url: URL) -> String {
        Redactor.redact(url.absoluteString)
    }

    /// The URL without userinfo, for Codable persistence and diagnostics.
    static func urlWithoutUserinfo(_ url: URL) -> URL {
        guard url.user != nil || url.password != nil else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        if let stripped = components?.url {
            return stripped
        }
        // Fallback: never encode the raw absolute string when components fail.
        return URL(string: Redactor.redact(url.absoluteString)) ?? url
    }

    /// Whether a header carries credentials. One definition shared by Codable
    /// redaction, log descriptions, and redirect header stripping.
    static func isSensitiveHeader(_ name: String) -> Bool {
        let lowercased = name.lowercased()
        return lowercased.hasPrefix("anthropic-")
            || sensitiveFragments.contains(where: { lowercased.contains($0) })
    }

    static func headers(_ headers: [String: String]) -> String {
        headers.keys.sorted().map { key in
            "\(key): \(redactedHeaders(headers)[key] ?? "<redacted>")"
        }.joined(separator: ", ")
    }

    static func redactedHeaders(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in headers {
            if isSensitiveHeader(name) {
                result[name] = "<redacted>"
            } else {
                result[name] = Redactor.redact(value)
            }
        }
        return result
    }
}

/// Redirect policy for API calls made through `URLSessionTransport`.
///
/// A redirect to another origin (scheme, host, or effective port differs) is
/// refused, as is any https-to-http downgrade: the second origin never
/// receives the request, so no credential header can leak to it. Same-origin
/// redirects are followed with headers intact. As defense in depth, if a
/// future code path ever follows a redirect to another origin, it must go
/// through ``requestByStrippingSensitiveHeaders(_:)`` first.
package enum HTTPRedirectPolicy {
    private static let downgrade = "The server tried to redirect from https to http; refused"
    private static let otherOrigin = "The server tried to redirect to another origin; refused"

    /// A transport that refused to follow a redirect: trying again gives the same answer.
    package static func isRefusal(_ error: any Error) -> Bool {
        guard case let .network(reason)? = error as? VersaillesError else { return false }
        return reason == downgrade || reason == otherOrigin
    }

    /// Statuses URLSession would normally follow when a Location is present.
    static let redirectStatusCodes: Set<Int> = [301, 302, 303, 307, 308]

    static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(for: lhs) == effectivePort(for: rhs)
    }

    static func isDowngrade(from original: URL, to target: URL) -> Bool {
        original.scheme?.lowercased() == "https" && target.scheme?.lowercased() == "http"
    }

    /// Nil when the redirect may be followed; otherwise a clear refusal reason.
    static func refusalReason(from original: URL, to target: URL) -> String? {
        if sameOrigin(original, target) { return nil }
        if isDowngrade(from: original, to: target) {
            return downgrade
        }
        return otherOrigin
    }

    /// A copy of the request without any credential-carrying header. Defense
    /// in depth for any path that might follow a cross-origin redirect: the
    /// current delegate refuses those instead of following them stripped.
    static func requestByStrippingSensitiveHeaders(_ request: URLRequest) -> URLRequest {
        guard let url = request.url else { return request }
        var stripped = URLRequest(url: url, cachePolicy: request.cachePolicy, timeoutInterval: request.timeoutInterval)
        stripped.httpMethod = request.httpMethod
        stripped.httpBody = request.httpBody
        if let bodyStream = request.httpBodyStream {
            stripped.httpBodyStream = bodyStream
        }
        for (name, value) in request.allHTTPHeaderFields ?? [:] where !HTTPSafeDescription.isSensitiveHeader(name) {
            stripped.setValue(value, forHTTPHeaderField: name)
        }
        return stripped
    }
}

/// A transport abstraction that makes provider implementations testable without network access.
public protocol HTTPTransport: Sendable {
    /// Sends one request and returns the complete response.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Streams response bytes, suitable for server-sent events.
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error>
    /// Opens a connection to `host` ahead of the first real request (TCP, TLS, HTTP/2), with no
    /// credentials, no body and no model usage. Wrappers forward it; the default does nothing.
    func warmUp(host: String, port: Int) async
    /// Whether whoever is at `url` says anything to a request with no credentials and no body, within a few seconds.
    func answers(_ url: URL) async -> Bool
}

public extension HTTPTransport {
    func warmUp(host: String, port: Int) async {}
    func answers(_ url: URL) async -> Bool { false }
}

#if !os(Windows)
public extension URLSession {
    /// For who made a session and is done with it, in place of `finishTasksAndInvalidate()`.
    ///
    /// Foundation on Linux ends the whole program when a session goes away with a secure connection still open: libcurl tells it of
    /// each connection it closes (seen with 8.18, of Ubuntu 26.04), and by then the object that listens is half gone. There, the
    /// session stays until the program ends.
    func letGo() {
        finishTasksAndInvalidate()
        #if os(Linux)
        KeptSessions.shared.keep(self)
        #endif
    }
}
#endif

#if os(Linux)
final class KeptSessions: @unchecked Sendable {
    static let shared = KeptSessions()
    private let lock = NSLock()
    private var sessions: [URLSession] = []
    func keep(_ session: URLSession) { lock.withLock { sessions.append(session) } }
    func holds(_ session: URLSession) -> Bool { lock.withLock { sessions.contains { $0 === session } } }
}
#endif

/// Reuses one session so HTTP/2 connections can stay warm. Windows uses WinHTTP for safe cancellation.
///
/// With a `KeepAlivePolicy` (the default), every https host it talks to keeps its connection open while the app
/// is in use and for `linger` after (one key-less HEAD when the connection has been quiet for `interval`); then
/// nothing more is sent. `nil` turns that off. A connection that died in silence is left behind (`LiveSession`).
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    #if os(Windows)
    typealias Session = WindowsHTTPSession
    #else
    typealias Session = HTTPConnections
    #endif
    let live: LiveSession<Session>
    let keepAlive: ConnectionKeepAlive?

    public convenience init(configuration: URLSessionConfiguration = .default, keepAlive policy: KeepAlivePolicy? = .standard) {
        #if os(Windows)
        let timeout = configuration.timeoutIntervalForRequest
        self.init(live: LiveSession(open: { WindowsHTTPSession(timeout: timeout) }, answers: Self.answers), keepAlive: policy)
        #else
        let configuration = configuration.copy() as? URLSessionConfiguration ?? configuration
        self.init(live: LiveSession(open: { HTTPConnections(configuration) }, answers: Self.answers), keepAlive: policy)
        #endif
    }

    init(live: LiveSession<Session>, keepAlive policy: KeepAlivePolicy?) {
        self.live = live
        keepAlive = policy.map { ConnectionKeepAlive(policy: $0, ping: { await live.check($0) }) }
    }

    deinit {
        if let keepAlive { Task { await keepAlive.stop() } }
    }

    /// Tells the keep-alive that `url`'s host was just used. Only https: a local server needs no warm connection.
    private func noteUse(_ url: URL) {
        guard let keepAlive, url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return }
        let port = url.port ?? 443
        Task { await keepAlive.noteUse(host: host, port: port) }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        noteUse(request.url)
        #if os(Windows)
        return try await live.current.send(request)
        #else
        let urlRequest = makeURLRequest(request)
        let (data, response) = try await live.current.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VersaillesError.network("Response was not HTTP")
        }
        // A refused cross-origin redirect surfaces here as its unfollowed 3xx
        // response (the delegate is what stops the follow). Translate it into
        // a clear error instead of returning the redirect as a normal result.
        if HTTPRedirectPolicy.redirectStatusCodes.contains(httpResponse.statusCode),
           let location = Self.headerValue("Location", in: httpResponse),
           let target = URL(string: location, relativeTo: request.url)?.absoluteURL,
           let reason = HTTPRedirectPolicy.refusalReason(from: request.url, to: target) {
            throw VersaillesError.network(reason)
        }
        return HTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: Self.headers(from: httpResponse),
            body: data
        )
        #endif
    }

    public func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        noteUse(request.url)
        let fresh = HTTPConnectionScope.requiresFreshConnection
        if fresh { freshSessionsLock.withLock { freshSessions += 1 } }
        #if os(Windows)
        return live.current.stream(request, fresh: fresh)
        #else
        // A session keeps its own connections, so a request on one made for it cannot land on a connection of another.
        let current = live.current
        let connections = fresh ? current.others() : current
        let urlRequest = makeURLRequest(request)
        return AsyncThrowingStream<Data, Error> { continuation in
            let task = connections.session.dataTask(with: urlRequest)
            connections.delegate.register(continuation, for: task.taskIdentifier)
            continuation.onTermination = { _ in
                task.cancel()
                connections.delegate.unregister(task.taskIdentifier)
            }
            task.resume()
        }
        #endif
    }

    /// How many requests went out on a session of their own (`HTTPConnectionScope`), for the tests.
    var freshSessionsOpened: Int { freshSessionsLock.withLock { freshSessions } }
    private let freshSessionsLock = NSLock()
    private var freshSessions = 0

    /// Establishes transport connectivity without credentials, a request body, or model usage. The pill opening
    /// counts as a use: the connection is then kept for the keep-alive's `linger`.
    public func warmUp(host: String, port: Int) async {
        guard !host.isEmpty else { return }
        await keepAlive?.noteUse(host: host, port: port)
        await live.check(.init(host: host, port: port))
    }

    public func answers(_ url: URL) async -> Bool {
        await Self.head(on: live.current, url: url)
    }

    /// What it answers does not matter, only that it did and the connection it leaves open.
    private static func answers(on session: Session, at endpoint: ConnectionKeepAlive.Endpoint) async -> Bool {
        var components = URLComponents()
        components.scheme = "https"
        components.host = endpoint.host
        components.port = endpoint.port
        guard !endpoint.host.isEmpty, let url = components.url else { return false }
        return await head(on: session, url: url)
    }

    /// One HEAD with no credentials and no body. Any answer at all counts.
    private static func head(on session: Session, url: URL) async -> Bool {
        #if os(Windows)
        return (try? await session.send(HTTPRequest(url: url, method: "HEAD", timeout: .seconds(3)))) != nil
        #else
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        return (try? await session.data(for: request)) != nil
        #endif
    }

    #if !os(Windows)
    private func makeURLRequest(_ request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        if let timeout = request.timeout {
            urlRequest.timeoutInterval = Self.timeInterval(timeout)
        }
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    private static func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields where String(describing: key).lowercased() == name.lowercased() {
            return String(describing: value)
        }
        return nil
    }

    private static func headers(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            result[String(describing: key)] = String(describing: value)
        }
        return result
    }

    private static func timeInterval(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
    #endif
}

#if !os(Windows)
/// A `URLSession` with its delegate. Whoever sends on it holds it, so one that was changed for another is let go when its last
/// request ends (task identifiers are per session, so each has a delegate of its own).
final class HTTPConnections: Sendable {
    let session: URLSession
    let delegate: HTTPStreamDelegate
    private let configuration: URLSessionConfiguration

    init(_ configuration: URLSessionConfiguration) {
        self.configuration = configuration
        #if canImport(FoundationNetworking)
        if let spare = SpareSessions.shared.take(for: configuration) {
            (session, delegate) = (spare.session, spare.delegate)
            return
        }
        #endif
        delegate = HTTPStreamDelegate()
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// Others like these, with no connection of theirs.
    func others() -> HTTPConnections { HTTPConnections(configuration) }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        // Let go before the task exists, the session would refuse to make it.
        defer { withExtendedLifetime(self) {} }
        return try await session.data(for: request)
    }

    deinit {
        #if canImport(FoundationNetworking)
        SpareSessions.shared.keep(.init(session: session, delegate: delegate, configuration: configuration))
        #else
        session.finishTasksAndInvalidate()
        #endif
    }
}

#if canImport(FoundationNetworking)
/// Sessions nobody sends on any more, to be used again. On Linux one that goes away with a connection still open ends the
/// program (Swift 6.4.4: "_MultiHandle deallocated with non-zero retain count"), so none ever goes away, and each keeps a socket.
///
/// The first `limit` are kept as they are. From then on the one let go the longest ago is used again: the one whose old
/// connections are the least likely to be tried, since the system does not use one idle for about two minutes.
final class SpareSessions: @unchecked Sendable {
    struct Spare {
        let session: URLSession
        let delegate: HTTPStreamDelegate
        let configuration: URLSessionConfiguration
    }

    static let shared = SpareSessions()
    /// Of each configuration: a session cannot change its own.
    static let limit = 8

    private let lock = NSLock()
    private var spares: [Spare] = []

    func keep(_ spare: Spare) { lock.withLock { spares.append(spare) } }

    func take(for configuration: URLSessionConfiguration) -> Spare? {
        lock.withLock {
            let like = spares.indices.filter { spares[$0].configuration === configuration }
            guard like.count >= Self.limit, let oldest = like.first else { return nil }
            return spares.remove(at: oldest)
        }
    }
}
#endif
#endif

/// Multiplexes URLSession data-task callbacks into independent async streams.
final class HTTPStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Lane {
        var continuation: AsyncThrowingStream<Data, Error>.Continuation
        var errorBody = Data()
    }

    private let lock = NSLock()
    private var lanes: [Int: Lane] = [:]
    private var refusedRedirects: [Int: String] = [:]

    func register(_ continuation: AsyncThrowingStream<Data, Error>.Continuation, for taskIdentifier: Int) {
        lock.lock()
        lanes[taskIdentifier] = Lane(continuation: continuation)
        lock.unlock()
    }

    func unregister(_ taskIdentifier: Int) {
        lock.lock()
        lanes.removeValue(forKey: taskIdentifier)
        lock.unlock()
    }

    /// Refuses cross-origin redirects (and https-to-http downgrades) before
    /// URLSession issues the second request, so no credential header reaches
    /// the other origin. Same-origin redirects keep the proposed request and
    /// its headers. `session.data(for:)` consults this delegate too; the
    /// refusal then surfaces to `send` as the unfollowed 3xx response, which
    /// `URLSessionTransport.send` translates into the same clear error.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let target = request.url,
              let original = task.originalRequest?.url ?? task.currentRequest?.url else {
            completionHandler(nil)
            return
        }
        // Compare against both the first request and the current hop, so a
        // chain cannot drift origin one same-looking hop at a time.
        let reason = HTTPRedirectPolicy.refusalReason(from: original, to: target)
            ?? task.currentRequest?.url.flatMap { HTTPRedirectPolicy.refusalReason(from: $0, to: target) }
        if let reason {
            lock.lock()
            refusedRedirects[task.taskIdentifier] = reason
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard var lane = lanes[dataTask.taskIdentifier] else {
            lock.unlock()
            return
        }

        let statusCode = (dataTask.response as? HTTPURLResponse)?.statusCode
        if let statusCode, !(200..<300).contains(statusCode) {
            let remainingCapacity = max(0, 4096 - lane.errorBody.count)
            if remainingCapacity > 0 {
                lane.errorBody.append(data.prefix(remainingCapacity))
            }
            lanes[dataTask.taskIdentifier] = lane
            lock.unlock()
            return
        }
        lanes[dataTask.taskIdentifier] = lane
        let continuation = lane.continuation
        lock.unlock()

        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        guard let lane = lanes.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        let refusedReason = refusedRedirects.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        if let refusedReason {
            lane.continuation.finish(throwing: VersaillesError.network(refusedReason))
            return
        }
        if let error {
            lane.continuation.finish(throwing: error)
            return
        }
        if let statusCode, !(200..<300).contains(statusCode) {
            let text = String(data: lane.errorBody, encoding: .utf8) ?? ""
            lane.continuation.finish(throwing: VersaillesError.http(
                status: statusCode,
                bodyPreview: Redactor.httpBodyPreview(text)
            ))
            return
        }
        lane.continuation.finish()
    }
}
