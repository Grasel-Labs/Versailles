import CWinNative
import Foundation
import VersaillesProviders
import VersaillesRuntime
import WinSDK

extension WindowsVoiceModels {
    /// The original Windows 10 installer target has neither curl nor tar.
    static func resume(_ file: WindowsVoiceModel.File, at part: URL, tick: @escaping @Sendable () async -> Void) async throws {
        guard let url = URL(string: file.url), url.scheme == "https" else { throw Failure.download }
        if !FileManager.default.fileExists(atPath: part.path) {
            try Data().write(to: part, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        let offset = try handle.seekToEnd()
        let headers = offset == 0 ? [:] : ["Range": "bytes=\(offset)-"]
        let request = HTTPRequest(url: url, headers: headers)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await WindowsHTTPSession().download(request, redirects: .validate { _, target in
                    guard target.scheme == "https" else { throw Failure.download }
                }, headers: { response in
                    if response.statusCode == 200 {
                        // The server ignored Range and started over.
                        try handle.truncate(atOffset: 0)
                        try handle.seek(toOffset: 0)
                    } else {
                        let range = response.headers.first { $0.key.lowercased() == "content-range" }?.value
                        guard response.statusCode == 206,
                              range == "bytes \(offset)-\(file.bytes - 1)/\(file.bytes)" else { throw Failure.download }
                    }
                }, chunk: { data in
                    guard try handle.offset() + UInt64(data.count) <= UInt64(file.bytes) else { throw Failure.download }
                    try handle.write(contentsOf: data)
                })
            }
            group.addTask {
                let limit = ContinuousClock.now + .seconds(3600)
                while ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(300))
                    await tick()
                }
                throw Failure.download
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    /// Takes out whatever an earlier version left under this name: a file, a
    /// link (the link itself; what it points at is never touched) or a folder.
    /// A file the engine still holds open cannot come out and says so.
    static func replace(at url: URL, sleep: (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }) throws {
        let files = FileManager.default
        do {
            try SecureFileStorage.retryingBusyFile(sleep: sleep) { try files.removeItem(at: url) }
        } catch {
            if SecureFileStorage.isNotFoundError(error) { return }
            throw Failure.inUse
        }
    }

    /// Removes `url`, waiting while Windows briefly holds it. True when it is gone; still held is false.
    @discardableResult
    @concurrent static func removeItem(
        at url: URL,
        sleep: @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) async -> Bool {
        do {
            try SecureFileStorage.retryingBusyFile(sleep: sleep) {
                try FileManager.default.removeItem(at: url)
            }
            return true
        } catch {
            return SecureFileStorage.isNotFoundError(error)
        }
    }

    /// Moves `source` to `destination`, waiting while Windows briefly holds either one.
    @concurrent static func moveItem(
        at source: URL,
        to destination: URL,
        sleep: @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) async throws {
        do {
            try SecureFileStorage.retryingBusyFile(sleep: sleep) {
                try FileManager.default.moveItem(at: source, to: destination)
            }
        } catch {
            throw Failure.inUse
        }
    }

    private static func windowsAttributes(of url: URL) -> DWORD {
        url.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
    }

    /// True when `url` is there, without opening it: a file another program holds unshared still counts.
    static func isPresent(_ url: URL) -> Bool {
        windowsAttributes(of: url) != DWORD(0xFFFF_FFFF)
    }

    /// True when `url` is a regular file, not a folder or a shortcut, checked without opening it.
    static func isRegularFile(_ url: URL) -> Bool {
        let attributes = windowsAttributes(of: url)
        guard attributes != DWORD(0xFFFF_FFFF) else { return false }
        // 0x10 is a directory and 0x400 a reparse point: a junction, a symbolic link, and the like.
        return attributes & DWORD(0x10) == 0 && attributes & DWORD(0x400) == 0
    }

    /// A folder the app itself makes for staging: a real folder, not a shortcut, whose whole name is a UUID.
    private static func isStagingLeftover(_ url: URL) -> Bool {
        guard UUID(uuidString: url.lastPathComponent) != nil else { return false }
        let attributes = windowsAttributes(of: url)
        guard attributes != DWORD(0xFFFF_FFFF) else { return false }
        // 0x10 is a directory and 0x400 a reparse point: a junction, a symbolic link, and the like.
        return attributes & DWORD(0x10) != 0 && attributes & DWORD(0x400) == 0
    }

    /// Deletes staging folders an earlier install left directly in `folder`. Returns the names that stayed.
    @concurrent static func removeLeftoverStagingFolders(
        in folder: URL,
        sleep: @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) async -> [String] {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        var left: [String] = []
        for name in names where UUID(uuidString: name) != nil {
            let url = folder.appendingPathComponent(name, isDirectory: true)
            guard isStagingLeftover(url) else { continue }
            if !(await removeItem(at: url, sleep: sleep)) { left.append(name) }
        }
        return left
    }

    @concurrent static func installEngine(
        _ packed: URL,
        in folder: URL,
        parts: [String: String] = WindowsVoiceModel.engineParts,
        sleep: @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) async throws {
        let files = FileManager.default
        let staging = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            let unpacked = versailles_win_unpack_voice(packed.path, staging.path, WindowsVoiceModel.engineFolder)
            try Task.checkCancellation()
            guard unpacked == 1, parts.allSatisfy({
                sha256(staging.appendingPathComponent($0)) == $1
            }) else { throw Failure.engine }
            for (name, digest) in parts {
                let final = folder.appendingPathComponent(name)
                guard try await pinnedFileState(final, sha: digest, sleep: sleep) != .matches else { continue }
                try replace(at: final, sleep: sleep)
                try await moveItem(at: staging.appendingPathComponent(name), to: final, sleep: sleep)
            }
        } catch {
            await removeItem(at: staging, sleep: sleep)
            throw error
        }
        await removeItem(at: staging, sleep: sleep)
    }
}
