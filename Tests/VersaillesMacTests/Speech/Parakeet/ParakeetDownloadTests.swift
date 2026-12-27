import CryptoKit
import Darwin
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore

@Suite("Parakeet download over local HTTP", .serialized)
struct ParakeetDownloadTests {
    @Test(.timeLimit(.minutes(5))) func corruptionFailsSHAAndDoesNotBecomeReady() async throws {
        try await withLocalServer(corrupt: true) { root, base in
            let manager = try makeManager(root: root, base: base, expectedContent: Data("hello world!".utf8))
            await #expect(throws: VersaillesError.self) { try await manager.download() }
            #expect(await manager.state == .notDownloaded)
            #expect(!FileManager.default.fileExists(atPath: manager.modelDirectory.appendingPathComponent("tiny.bin").path))
        }
    }

    @Test(.timeLimit(.minutes(5))) func fullCorruptPartialRestartsWithoutRange() async throws {
        try await withLocalServer { root, base in
            let manager = try makeManager(root: root, base: base)
            try FileManager.default.createDirectory(at: manager.modelDirectory, withIntermediateDirectories: true)
            try Data(repeating: 0, count: 11).write(to: manager.modelDirectory.appendingPathComponent("tiny.bin.partial"))
            try await manager.download()
            #expect(try Data(contentsOf: manager.modelDirectory.appendingPathComponent("tiny.bin")) == Data("hello world".utf8))
            let requests = try String(contentsOf: root.appendingPathComponent("requests.jsonl"), encoding: .utf8)
            #expect(!requests.contains("bytes=11-"))
        }
    }

    @Test(.timeLimit(.minutes(5))) func resumesPartialWithRangeThenRemoves() async throws {
        try await withLocalServer { root, base in
            let destination = root.appendingPathComponent("model")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try Data("hello ".utf8).write(to: destination.appendingPathComponent("tiny.bin.partial"))
            let manager = try makeManager(root: root, base: base)
            try await manager.download()
            #expect(await manager.state == .ready)
            #expect(try Data(contentsOf: destination.appendingPathComponent("tiny.bin")) == Data("hello world".utf8))
            let requests = try String(contentsOf: root.appendingPathComponent("requests.jsonl"), encoding: .utf8)
            #expect(requests.contains("bytes=6-"))
            try await manager.remove()
            #expect(await manager.state == .notDownloaded)
        }
    }

    /// A partial whose size is not a multiple of the 64 KiB write buffer used to freeze progress
    /// (it published only on exact multiples of 4 MiB). Progress is now published by threshold.
    @Test(.timeLimit(.minutes(5))) func resumeFromUnalignedPartialStillPublishesProgress() async throws {
        // 10 MB that repeat every 256 bytes, put together by blocks: one closure per byte took most of this test's time.
        let block = Data((0..<256).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        var bytes = Data(capacity: 10 * 1024 * 1024)
        for _ in 0..<(10 * 1024 * 1024 / block.count) { bytes.append(block) }
        let content = bytes
        try await withLocalServer(content: content) { root, base in
            let destination = root.appendingPathComponent("model")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try content.prefix(100_001).write(to: destination.appendingPathComponent("tiny.bin.partial"))
            let manager = try makeManager(root: root, base: base, expectedContent: content)
            // Listening before it starts and until it is ready: from this machine the whole file takes a few milliseconds.
            let states = await manager.states
            try await manager.download()
            var values: [Double] = []
            for await state in states {
                if case .downloading(let progress) = state { values.append(progress) }
                if state == .ready { break }
            }
            let intermediate = values.filter { $0 > 0 && $0 < 1 }
            #expect(intermediate.count == 2, "one each 4 MB: \(values)")
            #expect(intermediate == intermediate.sorted())
        }
    }

    @Test(.timeLimit(.minutes(5))) func cancellationPreservesPartialBytes() async throws {
        try await withLocalServer(content: Data(repeating: 7, count: 64 * 1024 * 1024), stopsAfter: 2 * 1024 * 1024) { root, base in
            let manager = try makeManager(root: root, base: base)
            try FileManager.default.createDirectory(at: manager.modelDirectory, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 1024).write(to: manager.modelDirectory.appendingPathComponent("tiny.bin.partial"))
            let task = Task { try await manager.download() }
            await pollWhile(every: .milliseconds(10)) {
                if case .downloading = await manager.state { return false }
                return true
            }
            await manager.cancelDownload()
            await #expect(throws: VersaillesError.self) { try await task.value }
            #expect(await manager.state == .notDownloaded)
            #expect(FileManager.default.fileExists(atPath: manager.modelDirectory.appendingPathComponent("tiny.bin.partial").path))
        }
    }

    @Test(.timeLimit(.minutes(5))) func removeIsRefusedWhileDownloadingThenAllowedAfterCancel() async throws {
        try await withLocalServer(content: Data(repeating: 7, count: 64 * 1024 * 1024), stopsAfter: 2 * 1024 * 1024) { root, base in
            let manager = try makeManager(root: root, base: base)
            let task = Task { try await manager.download() }
            await pollWhile(every: .milliseconds(10)) {
                if case .downloading = await manager.state { return false }
                return true
            }
            await #expect(throws: VersaillesError.self) { try await manager.remove() }
            #expect(FileManager.default.fileExists(atPath: manager.modelDirectory.path))
            await manager.cancelDownload()
            await #expect(throws: VersaillesError.self) { try await task.value }
            try await manager.remove()
            #expect(!FileManager.default.fileExists(atPath: manager.modelDirectory.path))
            #expect(await manager.state == .notDownloaded)
        }
    }

    /// Taken one byte at a time, a model of 600 MB costs 600 million turns of a loop.
    @Test(.timeLimit(.minutes(5))) func theFileComesInPiecesNotInBytes() async throws {
        let content = Data(repeating: 7, count: 8 * 1024 * 1024)
        try await withLocalServer(content: content) { root, base in
            let (transfer, handle, partial) = try await openTransfer(root: root, base: base)
            var sizes: [Int] = []
            for await size in transfer.write(to: handle) { sizes.append(size) }
            try await transfer.finished()
            try handle.close()
            #expect(sizes.reduce(0, +) == content.count)
            #expect(sizes.count < content.count / 1024 && sizes.allSatisfy { $0 <= ParakeetTransfer.step })
            #expect(try Data(contentsOf: partial) == content)
        }
    }

    /// The file is closed right after: a piece written later would go to whatever is open there by then.
    @Test(.timeLimit(.minutes(5))) func nothingIsWrittenOnceACancelledTransferHasFinished() async throws {
        try await withLocalServer(content: Data(repeating: 7, count: 64 * 1024 * 1024), stopsAfter: 2 * 1024 * 1024) { root, base in
            let (transfer, handle, partial) = try await openTransfer(root: root, base: base)
            let task = Task {
                for await _ in transfer.write(to: handle) {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                try await transfer.finished()
            }
            await #expect(throws: URLError.self) { try await task.value }
            let size = try handle.offset()
            #expect(size > 0 && size <= 2 * 1024 * 1024)
            #expect(try Data(contentsOf: partial).count == Int(size))
            await #expect(throws: URLError.self) { try await transfer.finished() }
            #expect(try handle.offset() == size)
            try handle.close()
        }
    }

    /// As on a full disk: the reason reaches the person, and not only that the transfer was cancelled.
    @Test(.timeLimit(.minutes(5))) func aPieceThatCannotBeWrittenEndsTheTransferWithTheReason() async throws {
        try await withLocalServer(content: Data(repeating: 7, count: 8 * 1024 * 1024)) { root, base in
            let (transfer, handle, partial) = try await openTransfer(root: root, base: base)
            try handle.close()
            let readOnly = try FileHandle(forReadingFrom: partial)
            for await _ in transfer.write(to: readOnly) {}
            await #expect(throws: CocoaError.self) { try await transfer.finished() }
            try readOnly.close()
        }
    }

    private func openTransfer(root: URL, base: URL) async throws -> (ParakeetTransfer, FileHandle, URL) {
        let partial = root.appendingPathComponent("tiny.bin.partial")
        try Data().write(to: partial)
        let transfer = ParakeetTransfer(URLRequest(url: base.appendingPathComponent("tiny.bin")), in: .shared)
        let response = try await transfer.response()
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        return (transfer, try FileHandle(forWritingTo: partial), partial)
    }

    private func makeManager(root: URL, base: URL, expectedContent: Data? = nil) throws -> ParakeetModelManager {
        let content = try expectedContent ?? Data(contentsOf: root.appendingPathComponent("payload/tiny.bin"))
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        return ParakeetModelManager(
            modelDirectory: root.appendingPathComponent("model"), remoteBaseURL: base,
            files: [ParakeetModelFile(path: "tiny.bin", size: Int64(content.count), sha256: digest)]
        )
    }

    /// `stopsAfter`: the server sends this much and then nothing, with the connection open, so the transfer cannot end first.
    private func withLocalServer(corrupt: Bool = false, content: Data? = nil, stopsAfter: Int? = nil, body: (URL, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let payload = root.appendingPathComponent("payload")
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let payloadData = content ?? Data((corrupt ? "corrupted!" : "hello world").utf8)
        try payloadData.write(to: payload.appendingPathComponent("tiny.bin"))
        let server = try LocalHTTPServer(content: payloadData, stopsAfter: stopsAfter, log: root.appendingPathComponent("requests.jsonl"))
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        try await body(root, URL(string: "http://127.0.0.1:\(server.port)")!)
    }
}

private final class LocalHTTPServer: @unchecked Sendable {
    private(set) var port: UInt16 = 0
    private let listener: Int32
    private let content: Data
    private let stopsAfter: Int?
    private let log: URL
    private var running = true
    private let lock = NSLock()

    init(content: Data, stopsAfter: Int? = nil, log: URL) throws {
        self.content = content
        self.stopsAfter = stopsAfter
        self.log = log
        signal(SIGPIPE, SIG_IGN)
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw VersaillesError.network("socket") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bindResult == 0, listen(listener, 8) == 0 else { close(listener); throw VersaillesError.network("listen") }
        var actual = address
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &actual, {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }) == 0 else { close(listener); throw VersaillesError.network("getsockname") }
        port = UInt16(bigEndian: actual.sin_port)
        Thread { [self] in acceptLoop() }.start()
    }

    private func acceptLoop() {
        while true {
            lock.lock(); let active = running; lock.unlock()
            guard active else { return }
            let client = accept(listener, nil, nil)
            if client < 0 { return }
            var request = Data()
            var byte: UInt8 = 0
            while !request.contains(Data("\r\n\r\n".utf8)), read(client, &byte, 1) == 1 { request.append(byte) }
            let text = String(decoding: request, as: UTF8.self)
            let range = text.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") }
            try? text.appending("\n").write(to: log, atomically: false, encoding: .utf8)
            var start = 0
            if let range, let value = range.split(separator: "=")[safe: 1]?.dropLast(), let offset = Int(value) { start = offset }
            let status = start > 0 ? "206 Partial Content" : "200 OK"
            let headers = "HTTP/1.1 \(status)\r\nContent-Length: \(content.count - start)\r\nContent-Range: bytes \(start)-\(content.count - 1)/\(content.count)\r\nConnection: close\r\n\r\n"
            _ = headers.withCString { write(client, $0, strlen($0)) }
            content.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress?.advanced(by: start) else { return }
                _ = write(client, base, min(content.count - start, stopsAfter ?? .max))
            }
            // Until the client leaves.
            if stopsAfter != nil { _ = read(client, &byte, 1) }
            close(client)
        }
    }

    func stop() {
        lock.lock(); running = false; lock.unlock()
        close(listener)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
