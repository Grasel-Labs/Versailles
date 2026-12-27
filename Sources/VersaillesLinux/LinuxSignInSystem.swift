import CLinux
import Foundation
import VersaillesCore
import VersaillesProviders

/// The Linux side of "Sign in with ChatGPT": random numbers, SHA-256 and the RSA check, the person's browser, and the listener
/// the browser comes back to. The rules are in `ChatGPTSignInModel.swift`, the same file the Mac uses.
enum SignInSystem {
    /// By the kernel: it is what keeps another page from ending the sign-in, so it can never be guessed.
    static func randomBytes(_ count: Int) -> Data {
        var random = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &random) })
    }

    static let pageFont = "system-ui,sans-serif"

    static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { versailles_sha256($0.baseAddress, $0.count, &digest) }
        return Data(digest)
    }

    static func isRS256Signature(_ signature: Data, of message: Data, modulus: Data, exponent: Data) -> Bool {
        // As long as its key, and a smaller number (RFC 8017, 8.2.2 and 5.2.2): the library takes the same signature written in
        // other ways.
        guard let first = modulus.first, first != 0, !exponent.isEmpty, signature.count == modulus.count,
              signature.lexicographicallyPrecedes(modulus) else { return false }
        return versailles_rsa_signed([UInt8](modulus), Int32(modulus.count), [UInt8](exponent), Int32(exponent.count),
                                     [UInt8](sha256(message)), [UInt8](signature), Int32(signature.count)) != 0
    }

    /// In the person's browser. Only `https`, and the address is never written anywhere: it may carry the ID token hint.
    @MainActor static func openBrowser(_ url: URL, launch: @MainActor (URL) -> Bool = show) -> Bool {
        url.scheme?.lowercased() == "https" && launch(url)
    }

    @MainActor private static func show(_ url: URL) -> Bool {
        guard defaultHandler(of: "x-scheme-handler/https") != nil else { return false }
        Task {
            // The shell brings the browser to the front; without the extension the page still opens, maybe behind. With a browser
            // that opens neither way, the wait goes on with its button to cancel.
            do { try await WindowsApplicationController().open(url: url) } catch {
                g_app_info_launch_default_for_uri(url.absoluteString, nil, nil)
            }
        }
        return true
    }
}

// MARK: - Loopback callback

/// A one-purpose HTTP listener on a free port of 127.0.0.1. Answers the sign-in callback and refuses everything else.
/// One thread of its own holds every socket, from `start()` to `close()`; the others only leave it orders and wake it.
final class LoopbackCallbackListener: @unchecked Sendable {
    private struct Request: Sendable {
        var callback: [URLQueryItem]
        var connection: Int32
    }

    private struct Orders {
        var replies: [(connection: Int32, response: Data)] = []
        var stop = false
    }

    private struct Client {
        /// Which one came first: the number of a socket is used again.
        var turn: Int
        var head = Data()
        /// The request is whole and waits for its answer: nothing more is read.
        var asked = false
    }

    /// Spare connections of a browser are a few; past this, the oldest one still silent makes room.
    static let maximumConnections = 32

    private let path: String
    private let wanted: UInt16
    private let requests: AsyncStream<Request>
    private let received: AsyncStream<Request>.Continuation
    private let serving = DispatchGroup()
    /// Guards `orders` and `waker`, which two threads touch.
    private let lock = NSLock()
    private var orders = Orders()
    /// The end of the pipe that wakes the thread.
    private var waker: Int32 = -1
    /// The chosen port, once listening.
    private(set) var port: UInt16?
    /// The address the system bound it to.
    private(set) var boundAddress: String?

    /// `port` 0: any free one, as the app always asks.
    init(path: String, port: UInt16 = 0) throws {
        self.path = path
        wanted = port
        (requests, received) = AsyncStream<Request>.makeStream()
    }

    /// Starts listening and returns the redirect URI with the chosen port.
    func start() async throws -> String {
        guard let (server, host, port) = Self.listening(on: wanted) else { throw ChatGPTSignInError.callbackUnavailable }
        var ends: [Int32] = [-1, -1]
        guard pipe2(&ends, Int32(O_CLOEXEC | O_NONBLOCK)) == 0 else {
            Glibc.close(server)
            throw ChatGPTSignInError.callbackUnavailable
        }
        let (wake, waker) = (ends[0], ends[1])
        (self.boundAddress, self.port) = (host, port)
        lock.withLock { self.waker = waker }
        serving.enter()
        Thread.detachNewThread { [self] in
            serve(server, wake)
            serving.leave()
        }
        try Task.checkCancellation()
        return "http://127.0.0.1:\(port)\(path)"
    }

    /// The first callback that satisfies `isExpected`. Others get a refusal and the wait goes on, so
    /// another local page cannot end the sign-in.
    func callback(where isExpected: @Sendable ([URLQueryItem]) -> Bool) async throws -> [URLQueryItem] {
        for await request in requests {
            if isExpected(request.callback) {
                reply(200, CallbackHTTP.accepted, to: request.connection)
                return request.callback
            }
            reply(400, CallbackHTTP.refused, to: request.connection)
        }
        throw ChatGPTSignInError.cancelled
    }

    /// Closes the port and every open connection, and returns once the system released the port.
    func close() async {
        order { $0.stop = true }
        // Not cancellable: the caller is often already cancelled, and the port must be free when this returns.
        await withCheckedContinuation { done in
            serving.notify(queue: .global()) { done.resume() }
        }
    }

    private func reply(_ status: Int, _ text: String, to connection: Int32) {
        order { $0.replies.append((connection, CallbackHTTP.response(status, text))) }
    }

    private func order(_ change: (inout Orders) -> Void) {
        lock.withLock {
            change(&orders)
            if waker >= 0 { _ = write(waker, [1], 1) }
        }
    }

    // MARK: The thread

    private func serve(_ server: Int32, _ wake: Int32) {
        var clients: [Int32: Client] = [:], turn = 0
        defer {
            clients.keys.forEach { Glibc.close($0) }
            Glibc.close(server)
            lock.withLock {
                Glibc.close(waker)
                waker = -1
            }
            Glibc.close(wake)
            received.finish()
        }
        while true {
            let reading = clients.filter { !$0.value.asked }.map(\.key)
            var polled = ([wake, server] + reading).map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            guard poll(&polled, nfds_t(polled.count), -1) > 0 else {
                if errno == EINTR { continue }
                return
            }
            for (index, socket) in reading.enumerated() where polled[index + 2].revents != 0 { read(socket, &clients) }
            if polled[1].revents != 0 {
                let socket = accept4(server, nil, nil, Int32(SOCK_CLOEXEC.rawValue | SOCK_NONBLOCK.rawValue))
                if socket >= 0 {
                    if clients.count >= Self.maximumConnections, let oldest = clients.filter({ !$0.value.asked }).min(by: { $0.value.turn < $1.value.turn })?.key {
                        clients[oldest] = nil
                        Glibc.close(oldest)
                    }
                    turn += 1
                    clients[socket] = Client(turn: turn)
                }
            }
            if polled[0].revents != 0 {
                var bytes = [UInt8](repeating: 0, count: 64)
                _ = Glibc.read(wake, &bytes, bytes.count)
                let taken = lock.withLock {
                    defer { orders.replies = [] }
                    return orders
                }
                for reply in taken.replies where clients.removeValue(forKey: reply.connection) != nil { Self.answer(reply.response, to: reply.connection) }
                if taken.stop { return }
            }
        }
    }

    private func read(_ socket: Int32, _ clients: inout [Int32: Client]) {
        guard var client = clients[socket] else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = recv(socket, &buffer, buffer.count, 0)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        if count > 0 {
            client.head.append(contentsOf: buffer.prefix(count))
            switch CallbackHTTP.read(client.head, path: path) {
            case .incomplete:
                clients[socket] = client
                return
            case .tooLong:
                break
            case .notFound:
                clients[socket] = nil
                return Self.answer(CallbackHTTP.response(404, CallbackHTTP.missing), to: socket)
            case let .callback(items):
                client.head = Data()
                client.asked = true
                clients[socket] = client
                received.yield(Request(callback: items, connection: socket))
                return
            }
        }
        clients[socket] = nil
        Glibc.close(socket)
    }

    /// Sends the whole answer and closes the connection. It is far smaller than what the system keeps for a new connection, so
    /// it never waits for the browser.
    private static func answer(_ response: Data, to socket: Int32) {
        response.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(socket, bytes.baseAddress.map { $0 + sent }, bytes.count - sent, Int32(MSG_NOSIGNAL))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                sent += count
            }
        }
        shutdown(socket, Int32(SHUT_WR))
        Glibc.close(socket)
    }

    // MARK: Sockets

    /// Bound to 127.0.0.1 alone, so no other machine reaches it. Without `SO_REUSEPORT` no other program can share the port and
    /// take the one-time code. A program started during the sign-in does not keep it open.
    private static func listening(on wanted: UInt16) -> (server: Int32, host: String, port: UInt16)? {
        let server = socket(AF_INET, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue | SOCK_NONBLOCK.rawValue), 0)
        guard server >= 0 else { return nil }
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = wanted.bigEndian
        address.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian
        let isOpen = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, size) == 0 && listen(server, 16) == 0 && getsockname(server, $0, &size) == 0 }
        }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard isOpen, inet_ntop(AF_INET, &address.sin_addr, &text, socklen_t(text.count)) != nil else {
            Glibc.close(server)
            return nil
        }
        return (server, String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), UInt16(bigEndian: address.sin_port))
    }
}
