import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// A new version is brought, checked and put in, with a stand-in for the system that asks for the password.
@MainActor @Suite struct LinuxUpdateInstallTests {
    /// A P-256 key made for one test by the program that signs the real ones, and gone with its folder.
    private struct PassingKey {
        let file: URL, publicKey: [UInt8]

        init(in folder: URL) throws {
            file = folder.appending(path: UUID().uuidString)
            _ = try Self.openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", file.path)
            // X and Y are the end of it.
            publicKey = try Array(Self.openssl("ec", "-in", file.path, "-pubout", "-outform", "DER").suffix(64))
        }

        func sign(_ message: URL) throws -> Data { try Self.openssl("dgst", "-sha256", "-sign", file.path, message.path) }

        private static func openssl(_ arguments: String...) throws -> Data {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
            try process.run()
            let said = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
            return said
        }
    }

    /// The system: what it was asked to run, and how it ends.
    private final class System: @unchecked Sendable {
        private let lock = NSLock()
        private var _state: String? = "installed 0.3.0"
        private var _code: Int32 = 0, _asked: [[String]] = [], _input = Data(), _logins = 0
        var code: Int32 { get { lock.withLock { _code } } set { lock.withLock { _code = newValue } } }
        /// What `dpkg` says of the package.
        var state: String? { get { lock.withLock { _state } } set { lock.withLock { _state = newValue } } }
        var asked: [[String]] { lock.withLock { _asked } }
        var input: Data { lock.withLock { _input } }
        var logins: Int { get { lock.withLock { _logins } } set { lock.withLock { _logins = newValue } } }
        func run(_ arguments: [String], _ input: FileHandle) throws -> Int32 {
            let bytes = try input.readToEnd() ?? Data()
            return lock.withLock {
                _asked.append(arguments)
                _input = bytes
                return _code
            }
        }
    }

    private let root = FileManager.default.temporaryDirectory.appending(path: "versailles-update-" + UUID().uuidString)
    private let system = System(), center = NotificationCenter(), next = AppVersionNumber("0.3.1")!
    private var files: URL { root.appending(path: "files") }
    private var name: String { UpdateFeed.fileName(of: next, on: .linux) }

    enum Release: CaseIterable { case good, signedByAnother, listChanged, packageChanged, unsigned }

    /// What was published, and who the app believes. `site`: where the files are, when not beside the feed.
    private func publish(_ release: Release = .good, at site: String? = nil) throws -> (feed: URL, publicKey: [UInt8]) {
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let package = files.appending(path: name), list = files.appending(path: name + ".sha256"), key = try PassingKey(in: files)
        func write(_ content: String) throws {
            try Data(content.utf8).write(to: package)
            try Data("\(UpdateDigest.sha256(Data(content.utf8)))  \(name)\n".utf8).write(to: list)
        }
        try write("package")
        try key.sign(list).write(to: files.appending(path: name + ".sha256.sig"))
        if release == .listChanged { try write("PACKAGE") }
        if release == .packageChanged { try Data("PACKAGE".utf8).write(to: package) }
        let assets = [name, name + ".sha256"] + (release == .unsigned ? [] : [name + ".sha256.sig"])
        let feed = files.appending(path: "feed.json")
        try Data("""
        {"tag_name": "v\(next)", "assets": [\(assets.map {
            #"{"name": "\#($0)", "size": 7, "browser_download_url": "\#((site ?? files.absoluteString + "/") + $0)"}"#
        }.joined(separator: ","))]}
        """.utf8).write(to: feed)
        return (feed, release == .signedByAnother ? UpdateReleaseSignature.publicKey : key.publicKey)
    }

    private func installer(_ publicKey: [UInt8], current: String = "0.3.0") throws -> LinuxUpdateInstall {
        LinuxUpdateInstall(current: try #require(AppVersionNumber(current)), folder: root.appending(path: "Updates"), kept: root.appending(path: "kept"),
                           publicKey: publicKey, state: { [system] in system.state }, run: { [system] in try system.run($0, $1) })
    }

    private func model(_ install: LinuxUpdateInstall, _ feed: URL, _ bench: Bench) throws -> (UpdateModel, LinuxUpdates) {
        let transfer = UpdateTransfer(source: try #require(UpdateSource(localFeed: feed.absoluteString)))
        var work = UpdateModel.Work.live(install, from: transfer)
        // Not of the computer of the test.
        work.hasPower = { true }
        let model = UpdateModel(current: install.current, canReplace: true, settings: UpdateSettings(defaults: bench.defaults), work: work)
        return (model, LinuxUpdates(model, settings: bench.settings, notice: { _, _ in true }, sinceInput: { 60 },
                                    installed: { [system] in system.logins += 1 }, center: center))
    }

    private func clicked(_ model: UpdateModel, until isDone: (UpdateModel.Phase) -> Bool) async throws {
        let before = system.asked.count
        center.post(name: .versaillesUpdateRestart, object: nil)
        try await eventually("the system was asked") { system.asked.count > before && isDone(model.phase) }
    }

    @Test(arguments: Release.allCases) func onlyWhatWasSignedByWhoPublishesIsBrought(_ release: Release) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bench = try Bench()
        defer { bench.end() }
        let (feed, publicKey) = try publish(release), (model, updates) = try model(installer(publicKey), feed, bench)
        await model.look(asked: true)
        #expect(model.phase == (release == .good ? .ready(next) : .available(next)))
        let refusal: UpdateRefusal? = switch release {
        case .good, .unsigned: nil
        case .signedByAnother, .listChanged: .brokenSignature
        case .packageChanged: .wrongDigest
        }
        #expect(model.lastRefusal == refusal && system.asked.isEmpty)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Updates").path)) ?? []
        #expect(left == (release == .good ? ["ready"] : []))
        _ = updates
    }

    @Test func aClickPutsItInWithTheAppOpenAndThePersonIsAskedToLogIn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bench = try Bench()
        defer { bench.end() }
        let (feed, publicKey) = try publish(), install = try installer(publicKey), (model, updates) = try model(install, feed, bench)
        await model.look(asked: true)
        await bench.settings.show(welcome: false)
        let words = UpdateText(preferredLanguages: ["pt-BR"])
        try await eventually("the install button is in Settings") {
            await bench.settings.lines.contains(.button("general.updates.restart", "Instalar", .main))
        }
        #expect(await bench.settings.lines.contains(.row(words.automatic, words.automaticDetail)))
        // In the middle of a request it waits for the end.
        await updates.change(to: .acting)
        center.post(name: .versaillesUpdateRestart, object: nil)
        try await eventually("it waits") { model.restartsWhenFree }
        #expect(system.asked.isEmpty)
        await updates.change(to: .idle)
        try await eventually("it is in") { model.phase == .installed(next) && system.logins == 1 }
        #expect(system.asked == [["install", "0.3.1", try Data(contentsOf: files.appending(path: name + ".sha256")).base64EncodedString(),
                                  try Data(contentsOf: files.appending(path: name + ".sha256.sig")).base64EncodedString()]])
        #expect(system.input == Data("package".utf8), "the package goes by the input: the administrator opens no file of the person")
        #expect(try install.readyVersion() == nil && !model.installsOnLeaving)
        await model.look(asked: true)
        #expect(model.phase == .installed(next), "nothing more until the next login")
    }

    /// The code the installer ended with, and what is left to the person.
    @Test(arguments: [(126, .cancelled, true), (127, .notAllowed, true), (13, .busy, true), (14, .notInstalled, true), (1, .notInstalled, true),
                      (17, .noRoom, true), (10, .brokenSignature, false), (11, .wrongDigest, false), (12, .wrongVersion, false),
                      (15, .putBack, false), (16, .unfinished, false)] as [(Int32, UpdateRefusal, Bool)])
    func whatDidNotGoInIsSaidAndMayBeTriedAgain(code: Int32, refusal: UpdateRefusal, again: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bench = try Bench()
        defer { bench.end() }
        let (feed, publicKey) = try publish(), install = try installer(publicKey), (model, updates) = try model(install, feed, bench)
        await model.look(asked: true)
        system.code = code
        let expected = again ? UpdateModel.Phase.ready(next) : .available(next)
        try await clicked(model) { $0 == expected }
        #expect(model.lastRefusal == refusal && system.logins == 0)
        #expect(try install.readyVersion() == (again ? next : nil))
        guard again else { return }
        system.code = 0
        try await clicked(model) { $0 == .installed(next) }
        #expect(model.lastRefusal == nil)
        _ = updates
    }

    /// Whatever the installer ended with, "nothing changed" is only said when nothing did.
    @Test(arguments: ["installed 0.3.1", "unpacked 0.3.1", "half-installed 0.3.0", "unpacked 0.3.0", nil], [1, -1, 13, 14, 17, 127] as [Int32])
    func anExchangeThatStoppedIsNotSaidToHaveChangedNothing(state: String?, code: Int32) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (feed, publicKey) = try publish(), install = try installer(publicKey)
        let transfer = UpdateTransfer(source: try #require(UpdateSource(localFeed: feed.absoluteString)), publicKey: publicKey)
        try await install.bring(#require(try await transfer.offer()), from: transfer)
        (system.state, system.code) = (state, code)
        await #expect(throws: UpdateRefusal.unfinished) { try await install.putIn(next) }
        #expect(try install.readyVersion() == nil, "it is not offered as if it could go in again")
    }

    /// Nobody answers at that port of this computer.
    @Test func aNetworkThatFallsIsSaidAndItIsBroughtLater() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bench = try Bench()
        defer { bench.end() }
        let nowhere = "http://127.0.0.1:1/", (feed, publicKey) = try publish(at: nowhere), install = try installer(publicKey)
        let (model, updates) = try model(install, feed, bench)
        await model.look(asked: true)
        #expect(model.phase == .waiting(next) && model.lastRefusal == .connectionLost)
        await bench.settings.show(welcome: false)
        let words = UpdateText(preferredLanguages: ["pt-BR"])
        try await eventually("the refusal is said in Settings") {
            await bench.settings.lines.contains { "\($0)".contains(words.refusal(.connectionLost)) }
        }
        #expect(await bench.settings.lines.contains(.button("general.updates.look", words.lookNow, .plain)))
        _ = updates
        let (lost, _) = try self.model(install, #require(URL(string: nowhere + "feed.json")), bench)
        await lost.look(asked: false)
        #expect(lost.phase == .idle && lost.lastRefusal == nil, "nobody asked: nothing is said")
        await lost.look(asked: true)
        #expect(lost.phase == .failed && lost.lastRefusal == .offline)
    }

    @Test func everyRefusalHasItsOwnWordsInBothLanguages() {
        let withOwnWords: [UpdateRefusal] = [
            .brokenSignature, .wrongDigest, .wrongSize, .wrongName, .wrongVersion, .swappedFolder,
            .installerDidNotStart, .swapFailed, .busy, .notInstalled, .cancelled, .notAllowed, .noRoom,
            .unfinished, .offline, .connectionLost, .putBack,
        ]
        let sharedDefault: [UpdateRefusal] = [.unreadable, .otherApp, .otherTeam, .notApproved, .losesPermissions, .needsNewerSystem]
        let all = withOwnWords + sharedDefault
        let pt = UpdateText(preferredLanguages: ["pt-BR"]), en = UpdateText(preferredLanguages: ["en-US"])
        for refusal in all {
            #expect(!pt.refusal(refusal).isEmpty)
            #expect(!en.refusal(refusal).isEmpty)
            #expect(pt.refusal(refusal) != en.refusal(refusal), "missing translation for \(refusal)")
        }
        for language in ["pt-BR", "en-US"] {
            let words = UpdateText(preferredLanguages: [language])
            // Every refusal Linux can produce has its own sentence; the Mac-only ones share the default.
            let own = (withOwnWords + [.unreadable]).map(words.refusal)
            #expect(Set(own).count == own.count)
        }
    }

    /// The version before reads what this one saved, or the way back takes the person's settings away: both files refuse a key or a number
    /// they do not know. To change one of these, see "Voltar à versão anterior" in `docs/publicar-versao.md`.
    @Test func whatIsSavedIsWhatTheVersionBeforeReads() {
        #expect(OnboardingState.currentVersion == 1 && ProvidersConfiguration.currentVersion == 1)
        #expect(OnboardingStateValidator.rootAllowedKeys == [
            "version", "locale", "currentStep", "completedSteps", "skippedSteps", "welcomeAcknowledged", "permissionStatuses", "selectedSpeechEngine",
            "fastPathOnlyMode", "fastPathOnlyUserChoice", "configuredDecisionKeyPresent", "globalShortcut", "demoCompleted", "demoSkipped",
            "lastConnectionTest", "providerConnectionRecords",
        ])
        #expect(ConfigurationValidator.rootAllowedKeys == ["version", "providers"])
        #expect(ConfigurationValidator.providerAllowedKeys == [
            "id", "type", "displayName", "capabilities", "priority", "enabled", "baseURL", "model", "secretRef", "limits", "options",
        ])
        #expect(ConfigurationValidator.limitsAllowedKeys == ["maxQuestions", "contextTokens", "maxOutputTokens", "timeoutSeconds"])
        #expect(ConfigurationValidator.allowedOptionKeys == [
            "httpReferer", "xTitle", "localServer", "apiVersion", "includeStreamUsage", "voice", "responseFormat", "sampleRate", "locales",
        ])
    }

    @Test func aVersionThatDidNotServeIsNotBroughtAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bench = try Bench()
        defer { bench.end() }
        let (feed, publicKey) = try publish(), install = try installer(publicKey)
        try FileManager.default.createDirectory(at: install.kept, withIntermediateDirectories: true)
        try Data("0.3.1\n".utf8).write(to: install.kept.appending(path: "refused"))
        let (model, updates) = try model(install, feed, bench)
        updates.start()
        #expect(model.phase == .available(next))
        await model.look(asked: true)
        #expect(try model.phase == .available(next) && install.readyVersion() == nil)
    }

    /// The person put it in by hand, or somebody touched the files that wait.
    @Test func whatWaitsIsCheckedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (feed, publicKey) = try publish(), install = try installer(publicKey)
        let transfer = UpdateTransfer(source: try #require(UpdateSource(localFeed: feed.absoluteString)), publicKey: publicKey)
        let offer = try #require(try await transfer.offer())
        try await install.bring(offer, from: transfer)
        #expect(try install.readyVersion() == next)
        #expect(try installer(publicKey, current: "0.3.1").readyVersion() == nil)
        #expect(try install.readyVersion() == nil, "it went away")
        try await install.bring(offer, from: transfer)
        try Data("PACKAGE".utf8).write(to: root.appending(path: "Updates/ready/" + name))
        await #expect(throws: UpdateRefusal.wrongDigest) { try await install.putIn(next) }
        // With a list that agrees with it, only the signature tells.
        try await install.bring(offer, from: transfer)
        try Data("PACKAGE".utf8).write(to: root.appending(path: "Updates/ready/" + name))
        try Data("\(UpdateDigest.sha256(Data("PACKAGE".utf8)))  \(name)\n".utf8).write(to: root.appending(path: "Updates/ready/" + name + ".sha256"))
        await #expect(throws: UpdateRefusal.brokenSignature) { try await install.putIn(next) }
        // This package, signed as it is, offered as a newer one.
        let newer = UpdateOffer(version: try #require(AppVersionNumber("0.3.2")), image: offer.image)
        await #expect(throws: UpdateRefusal.wrongName) { try await install.bring(newer, from: transfer) }
        #expect(try system.asked.isEmpty && install.readyVersion() == nil)
    }

    @Test func nothingIsBroughtOnTheLastOfTheBatteryNorPaidByTheAmount() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        func computer(_ supplies: [[String: String]]) throws -> Bool {
            let folder = root.appending(path: UUID().uuidString)
            for (index, supply) in supplies.enumerated() {
                let place = folder.appending(path: "\(index)")
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                for (name, value) in supply { try Data((value + "\n").utf8).write(to: place.appending(path: name)) }
            }
            return LinuxSpending.hasPower(folder)
        }
        func battery(_ left: Int, _ status: String = "Discharging", scope: String = "System") -> [String: String] {
            ["type": "Battery", "status": status, "capacity": "\(left)", "scope": scope]
        }
        #expect(try computer([]) && computer([["type": "Mains", "online": "1"], battery(5, "Charging")]) && computer([battery(20)]))
        #expect(try !computer([battery(19)]) && !computer([battery(90), battery(4)]))
        #expect(try computer([battery(3, scope: "Device")]), "a mouse")
        #expect([1, 3].allSatisfy(LinuxSpending.isMetered) && ![0, 2, 4, nil].contains(where: LinuxSpending.isMetered))
    }

    @Test func onlyTheAppOfThePackageReplacesItself() {
        #expect(!LinuxUpdateInstall.canReplace(root) && !LinuxUpdateInstall.canReplace(nil))
    }

    /// Made once with `openssl dgst -sha256 -sign`, as in `scripts/sign-windows-update.sh`. Its private key was thrown away.
    @Test func aSignatureOfOpensslIsCheckedHere() throws {
        let message = Data("3cd492e850ae757a18f455783b25fe60f15354d84c1002fe987a15b18531c5c6  Versailles-Setup-0.2.2.exe\n".utf8)
        let key = try #require(UpdateReleaseSignature.key(from: """
            c788d789a0d7ee0da21dff2ea63e4b727f8ada8d4c6490a3665a3d2e626a6774\
            4298a48794639041d5ff122712ffd6708f52e2b53da6d4667f1f59939777a010
            """))
        let signature = try #require(Data(base64Encoded: """
            MEUCIQC41BAa25MuugCeEkJEkvluAzZ2rQTZgJMWKG0bIB+2dwIgRCtE1DTn2pVSY6WcU5Z0OWfAQHfZSBdw81DqwRbf4xU=
            """)), raw = try #require(UpdateReleaseSignature.raw(signature))
        #expect(UpdateReleaseSignature.verify(message: message, signature: signature, publicKey: key))
        #expect(UpdateReleaseSignature.verify(message: message, signature: raw, publicKey: key))
        #expect(!UpdateReleaseSignature.verify(message: message, signature: signature), "the one of the app is another")
        #expect(!UpdateReleaseSignature.verify(message: message + Data(" ".utf8), signature: signature, publicKey: key))
        for place in [0, 31, 32, 63] {
            var other = raw, another = key
            other[place] ^= 1
            another[place] ^= 1
            #expect(!UpdateReleaseSignature.verify(message: message, signature: other, publicKey: key))
            #expect(!UpdateReleaseSignature.verify(message: message, signature: signature, publicKey: another))
        }
        for nothing in [Data(), Data(repeating: 0, count: 64), signature.dropLast()] {
            #expect(!UpdateReleaseSignature.verify(message: message, signature: nothing, publicKey: key))
        }
        #expect(!UpdateReleaseSignature.verify(message: message, signature: signature, publicKey: []))
    }
}
