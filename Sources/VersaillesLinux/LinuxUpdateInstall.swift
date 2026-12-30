import Foundation
import CWinNative
import VersaillesCore
import VersaillesRuntime

/// A new version, brought and checked here and put in by `versailles-install`, which the system runs as the administrator after the
/// person typed the password in the system's own window. That one trusts nothing of this one, and checks everything again.
struct LinuxUpdateInstall: Sendable {
    /// Where the package puts the app, and what puts the next one in.
    static let programs = URL(fileURLWithPath: "/usr/lib/versailles", isDirectory: true)
    static let installer = programs.appending(path: "versailles-install")
    private static let pkexec = URL(fileURLWithPath: "/usr/bin/pkexec")

    let current: AppVersionNumber
    /// Of this person: what was brought waits here.
    var folder = Self.standardFolder
    /// Of the administrator: what the installer writes down.
    var kept = URL(fileURLWithPath: "/var/lib/versailles", isDirectory: true)
    var publicKey = UpdateReleaseSignature.publicKey
    /// What the system has of the package now, as `dpkg` says it: "installed 0.3.0". Nil when it does not say.
    var state: @Sendable () -> String? = Self.stateNow
    /// Runs the installer with a file as its input, and gives the code it ended with.
    var run: @Sendable (_ arguments: [String], _ input: FileHandle) async throws -> Int32 = Self.asAdministrator

    /// Only the app the package put there, and with everything that puts another one in.
    static func canReplace(_ app: URL?) -> Bool {
        app?.standardizedFileURL.path == programs.path && [installer, pkexec].allSatisfy { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static var standardFolder: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appending(path: "Versailles/Updates", directoryHint: .isDirectory)
    }

    private var ready: URL { folder.appending(path: "ready", directoryHint: .isDirectory) }

    /// A version that did not start here, or that the person gave up: not brought again.
    var refused: AppVersionNumber? {
        (try? String(contentsOf: kept.appending(path: "refused"), encoding: .utf8)).flatMap {
            AppVersionNumber($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // MARK: Bringing it

    func bring(_ offer: UpdateOffer, from transfer: UpdateTransfer) async throws {
        guard let image = offer.image, case let .signed(listURL, signatureURL) = image.digest else { throw UpdateRefusal.unreadable }
        var transfer = transfer
        transfer.publicKey = publicKey
        // Put together beside, and moved whole: a part of a version is not a ready one.
        let files = FileManager.default, coming = folder.appending(path: "coming", directoryHint: .isDirectory)
        try? files.removeItem(at: coming)
        try files.createDirectory(at: coming, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: coming) }
        let package = coming.appending(path: image.name)
        try await transfer.data(from: listURL).write(to: Self.list(of: package))
        try await transfer.data(from: signatureURL).write(to: Self.signature(of: package))
        do { try await transfer.download(image, to: package) } catch let error as UpdateTransferError {
            throw UpdateRefusal(error) ?? error
        }
        try check(package, version: offer.version)
        try discardReady()
        try files.moveItem(at: coming, to: ready)
    }

    /// Signature, name, newer version and digest, in that order.
    private func check(_ package: URL, version: AppVersionNumber, input: FileHandle? = nil) throws {
        guard let list = try? Data(contentsOf: Self.list(of: package)), let signature = try? Data(contentsOf: Self.signature(of: package))
        else { throw UpdateRefusal.unreadable }
        guard UpdateReleaseSignature.verify(message: list, signature: signature, publicKey: publicKey) else { throw UpdateRefusal.brokenSignature }
        guard package.lastPathComponent == UpdateFeed.fileName(of: version, on: .linux) else { throw UpdateRefusal.wrongName }
        guard version > current else { throw UpdateRefusal.wrongVersion }
        guard let digest = UpdateFeed.digest(of: package.lastPathComponent, in: list) else { throw UpdateRefusal.wrongDigest }
        let actual: String
        if let input {
            var hex = [CChar](repeating: 0, count: 65)
            guard versailles_win_sha256_fd(input.fileDescriptor, &hex) == 1 else { throw UpdateRefusal.unreadable }
            actual = String(decoding: hex.prefix(64).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        } else {
            actual = try UpdateDigest.sha256(of: package)
        }
        guard actual == digest else { throw UpdateRefusal.wrongDigest }
    }

    func discardReady() throws {
        if FileManager.default.fileExists(atPath: ready.path) { try FileManager.default.removeItem(at: ready) }
    }

    /// What was brought and still checks. What does not is thrown away.
    func readyVersion() throws -> AppVersionNumber? { try readyPackage()?.version }

    private func readyPackage(opening: Bool = false) throws -> (file: URL, version: AppVersionNumber, input: FileHandle?)? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: ready.path)) ?? []
        guard let name = names.first(where: { $0.hasSuffix(".deb") }) else { return nil }
        let file = ready.appending(path: name)
        do {
            guard let version = name.split(separator: "_").dropFirst().first.flatMap({ AppVersionNumber(String($0)) }) else { throw UpdateRefusal.wrongName }
            // It went in, or a newer one did, by hand.
            guard version > current else {
                try discardReady()
                return nil
            }
            let input = opening ? try FileHandle(forReadingFrom: file) : nil
            do {
                try check(file, version: version, input: input)
            } catch {
                try? input?.close()
                throw error
            }
            return (file, version, input)
        } catch {
            try? discardReady()
            throw error
        }
    }

    private static func list(of package: URL) -> URL { package.appendingPathExtension("sha256") }
    private static func signature(of package: URL) -> URL { list(of: package).appendingPathExtension("sig") }

    // MARK: Putting it in

    func putIn(_ version: AppVersionNumber) async throws {
        guard let ready = try readyPackage(opening: true), let input = ready.input, ready.version == version else { throw UpdateRefusal.unreadable }
        defer { try? input.close() }
        let list = try Data(contentsOf: Self.list(of: ready.file)), signature = try Data(contentsOf: Self.signature(of: ready.file))
        let code = try await run(["install", version.description, list.base64EncodedString(), signature.base64EncodedString()], input)
        if code == 0 {
            try? discardReady()
            return
        }
        var refusal = Self.refusal(of: code)
        // "Nothing changed" is only said after a look: whatever ended it may have come after the exchange.
        if refusal.mayBeTriedAgain, state() != "installed \(current)" { refusal = .unfinished }
        if !refusal.mayBeTriedAgain { try? discardReady() }
        throw refusal
    }

    /// The numbers of `Resources/linux/versailles-install`, and the two of `pkexec`: closed by the person, and not allowed.
    private static func refusal(of code: Int32) -> UpdateRefusal {
        switch code {
        case 126: .cancelled
        case 127: .notAllowed
        case 10: .brokenSignature
        case 11: .wrongDigest
        case 12: .wrongVersion
        case 13: .busy
        case 15: .putBack
        case 16: .unfinished
        case 17: .noRoom
        default: .notInstalled
        }
    }

    @Sendable static func stateNow() -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dpkg-query")
        process.arguments = ["-W", "-f", "${db:Status-Status} ${Version}", "versailles"]
        (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { return nil }
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: said, as: UTF8.self) : nil
    }

    @Sendable static func asAdministrator(_ arguments: [String], input: FileHandle) async throws -> Int32 {
        let process = Process()
        process.executableURL = pkexec
        // Without it, with no window to ask in, it would ask in a terminal.
        process.arguments = ["--disable-internal-agent", installer.path] + arguments
        // It refuses to run with a shell it does not know, and needs nothing of the rest.
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationReason == .exit ? $0.terminationStatus : -1) }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
    }
}
