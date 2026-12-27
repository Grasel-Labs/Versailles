import Foundation
import Testing
import VersaillesProviders
@testable import VersaillesLinux

/// What only the Linux side of the sign-in has: its listener and its browser. The rules of the sign-in are in
/// `ChatGPTSignInTests.swift`, which runs on every system.
@MainActor
@Suite("Sign in with ChatGPT: what Linux brings", .timeLimit(.minutes(5)))
struct LinuxChatGPTSignInTests {
    private let path = "/auth/callback"

    @Test func theListenerIsBoundToThisComputerAlone() async throws {
        let listener = try LoopbackCallbackListener(path: path)
        _ = try await listener.start()
        #expect(listener.boundAddress == "127.0.0.1")
        await listener.close()
    }

    @Test func noOtherProgramTakesThePortWhileItListens() async throws {
        let listener = try LoopbackCallbackListener(path: path)
        _ = try await listener.start()
        let other = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(other) }
        var on: Int32 = 1
        for option in [SO_REUSEADDR, SO_REUSEPORT] { #expect(setsockopt(other, SOL_SOCKET, option, &on, 4) == 0) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = try #require(listener.port).bigEndian
        #expect(inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(other, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bound != 0)
        await listener.close()
    }

    @Test func aPortInUseEndsTheSignInBeforeTheBrowser() async throws {
        let first = try LoopbackCallbackListener(path: path)
        _ = try await first.start()
        let second = try LoopbackCallbackListener(path: path, port: try #require(first.port))
        await #expect(throws: ChatGPTSignInError.callbackUnavailable) { try await second.start() }
        await second.close()
        await first.close()
    }

    @Test func spareConnectionsDoNotKeepTheReturnOut() async throws {
        let listener = try LoopbackCallbackListener(path: path)
        _ = try await listener.start()
        let port = try #require(listener.port)
        // Off the main thread, which this test holds while it waits for the answer.
        let callback = Task.detached { try await listener.callback { _ in true } }
        let idle = (0..<(LoopbackCallbackListener.maximumConnections + 8)).map { _ in connectSocket(ipv4: "127.0.0.1", port: port) }
        defer { idle.filter { $0 >= 0 }.forEach(closeSocket) }
        try #require(idle.allSatisfy { $0 >= 0 })
        // The oldest made room.
        #expect(serverEnds(idle[0], after: Data()))
        let browser = connectSocket(ipv4: "127.0.0.1", port: port)
        defer { closeSocket(browser) }
        #expect(answer(browser, to: "GET /auth/callback?state=a+b HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 200 OK"))
        #expect(try await callback.value == [URLQueryItem(name: "state", value: "a b")])
        await listener.close()
    }

    /// The library takes any number that leaves the same rest, and any count of zeros before it.
    @Test func aSignatureIsWrittenInOneWayOnly() throws {
        // The sum below has to fit in the length of the key. With one under three quarters of the largest, one signature in three
        // does. A short key is made at once, and the length is checked elsewhere.
        var key = try TestRSAKey(bits: 1024)
        while try #require(key.modulus.first) >= 0xC0 { key = try TestRSAKey(bits: 1024) }
        func isValid(_ signature: Data, _ message: Data) -> Bool {
            SignInSystem.isRS256Signature(Data(signature), of: message, modulus: key.modulus, exponent: key.exponent)
        }
        var isTried = false
        for turn in 0..<100 where !isTried {
            let message = Data("header.payload\(turn)".utf8), signature = try key.sign(message)
            #expect(isValid(signature, message))
            #expect(!isValid(Data([0]) + signature, message) && !isValid(signature.dropLast(), message))
            var sum = [UInt8](), carry = 0
            for (one, other) in zip(signature.reversed(), key.modulus.reversed()) {
                let digit = Int(one) + Int(other) + carry
                sum.append(UInt8(digit & 0xff))
                carry = digit >> 8
            }
            guard carry == 0 else { continue }
            isTried = true
            #expect(!isValid(Data(sum.reversed()), message))
        }
        #expect(isTried)
    }

    @Test func onlyASecurePageOfTheWebIsOpened() throws {
        let page = try #require(URL(string: "https://auth.openai.com/"))
        #expect(SignInSystem.openBrowser(page) { _ in true })
        #expect(!SignInSystem.openBrowser(page) { _ in false })
        for other in ["file:///usr/bin/xdg-open", "http://auth.openai.com/"] {
            #expect(!SignInSystem.openBrowser(try #require(URL(string: other))) { _ in true })
        }
    }

    private func answer(_ descriptor: Int, to request: String) -> String {
        let socket = Int32(descriptor)
        _ = send(socket, request, request.utf8.count, Int32(MSG_NOSIGNAL))
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var all = [UInt8](), buffer = [UInt8](repeating: 0, count: 2048)
        while case let count = recv(socket, &buffer, buffer.count, 0), count > 0 { all += buffer.prefix(count) }
        return String(decoding: all, as: UTF8.self)
    }
}
