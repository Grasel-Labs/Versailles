import CLinux
import Foundation
import Testing
@testable import VersaillesLinux

/// What the sign-in tests ask of the system. The Mac has the same names in `SignInTestSupport.swift`.
struct TestRSAKey: Sendable {
    let modulus: Data
    let exponent: Data
    /// As the library writes it.
    private let privateKey: String

    init(bits: Int) throws {
        // Any digest leaves the library ready.
        _ = SignInSystem.sha256(Data())
        let digits = String(bits)
        let key = try Self.expression("(genkey (rsa (nbits \(digits.utf8.count):\(digits))))")
        defer { gcry_sexp_release(key) }
        var made: gcry_sexp_t?
        try #require(gcry_pk_genkey(&made, key) == 0)
        defer { gcry_sexp_release(made) }
        (modulus, exponent) = (try Self.number("n", of: made), try Self.number("e", of: made))
        privateKey = try Self.text(made)
    }

    /// RSASSA-PKCS1-v1_5 with SHA-256.
    func sign(_ message: Data) throws -> Data {
        let hex = SignInSystem.sha256(message).map { String(Int($0) + 0x100, radix: 16).dropFirst() }.joined()
        let key = try Self.expression(privateKey), data = try Self.expression("(data (flags pkcs1) (hash sha256 #\(hex)#))")
        defer { [key, data].forEach(gcry_sexp_release) }
        var signed: gcry_sexp_t?
        try #require(gcry_pk_sign(&signed, data, key) == 0)
        defer { gcry_sexp_release(signed) }
        let signature = try Self.number("s", of: signed)
        return Data(repeating: 0, count: modulus.count - signature.count) + signature
    }

    private static func expression(_ text: String) throws -> gcry_sexp_t {
        var made: gcry_sexp_t?
        try #require(gcry_sexp_new(&made, text, text.utf8.count, 1) == 0)
        return try #require(made)
    }

    private static func text(_ expression: gcry_sexp_t?) throws -> String {
        var text = [CChar](repeating: 0, count: 16_384)
        try #require(gcry_sexp_sprint(expression, Int32(GCRYSEXP_FMT_ADVANCED.rawValue), &text, text.count) > 0)
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func number(_ name: String, of expression: gcry_sexp_t?) throws -> Data {
        let part = try #require(gcry_sexp_find_token(expression, name, 0))
        defer { gcry_sexp_release(part) }
        var count = 0
        let bytes = try #require(gcry_sexp_nth_data(part, 1, &count))
        return Data(bytes: bytes, count: count).drop { $0 == 0 }.reduce(into: Data()) { $0.append($1) }
    }
}

/// A connected socket, or -1.
func connectSocket(ipv4: String, port: UInt16) -> Int {
    let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    let isConnected = inet_pton(AF_INET, ipv4, &address.sin_addr) == 1 && withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
    }
    if isConnected { return Int(descriptor) }
    close(descriptor)
    return -1
}

func closeSocket(_ descriptor: Int) { close(Int32(descriptor)) }

/// Sends `data` and says whether the other side ends the connection within three seconds.
func serverEnds(_ descriptor: Int, after data: Data) -> Bool {
    let socket = Int32(descriptor)
    _ = data.withUnsafeBytes { send(socket, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
    var limit = timeval(tv_sec: 3, tv_usec: 0), byte: UInt8 = 0
    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    let count = recv(socket, &byte, 1, 0)
    return count == 0 || (count < 0 && errno != EAGAIN)
}

/// The addresses of this computer that another one would reach it by.
func nonLoopbackIPv4Addresses() -> [String] {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return [] }
    defer { freeifaddrs(first) }
    return sequence(first: first, next: { $0?.pointee.ifa_next }).prefix { $0 != nil }.compactMap { entry in
        guard let address = entry?.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            var place = $0.pointee.sin_addr
            _ = inet_ntop(AF_INET, &place, &text, socklen_t(text.count))
        }
        let name = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.hasPrefix("127.") ? nil : name
    }
}
